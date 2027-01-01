//! iOS-only streaming DF3 graph; DSP and audio lifecycle stay in Rust.
use super::dsp::{DfDspState, apply_deep_filter, calc_norm_alpha};
use super::slot::DenoiseBackend;
use super::{DF3_HOP_SAMPLES, DenoiseError, DenoiseStage};
use num_complex::Complex32;
use std::{collections::VecDeque, ffi::c_void, ptr::NonNull};

const ERB: usize = 32;
const DF: usize = 96;
const HISTORY: usize = 10;
const ORDER: usize = 5;
const BINS: usize = 481;
const LOOKAHEAD: usize = 2;

unsafe extern "C" {
    fn flspeak_df3_coreml_create(cpu_only: i32) -> *mut c_void;
    fn flspeak_df3_coreml_destroy(handle: *mut c_void);
    fn flspeak_df3_coreml_reset(handle: *mut c_void);
    fn flspeak_df3_coreml_process(
        handle: *mut c_void,
        erb: *const f32,
        spec: *const f32,
        mask: *mut f32,
        coefs: *mut f32,
        lsnr: *mut f32,
    ) -> i32;
}

pub(crate) struct CoreMlEngine {
    handle: NonNull<c_void>,
    cpu_only: bool,
    dsp: DfDspState,
    history: VecDeque<Vec<Complex32>>,
    current: Vec<Complex32>,
    enhanced: Vec<Complex32>,
    erb: [f32; ERB * HISTORY],
    spec: [f32; DF * HISTORY * 2],
    mask: [f32; ERB],
    tap_major: [f32; DF * ORDER * 2],
    freq_major: [f32; DF * ORDER * 2],
    warm: usize,
    alpha: f32,
}
// The Swift handle is exclusively owned by this engine and used serially.
// MLModel has no main-thread affinity; the slot transfers ownership, never shares it.
unsafe impl Send for CoreMlEngine {}

impl CoreMlEngine {
    pub(crate) fn new(cpu_only: bool) -> Result<Self, DenoiseError> {
        let handle = NonNull::new(unsafe { flspeak_df3_coreml_create(i32::from(cpu_only)) })
            .ok_or_else(|| DenoiseError::InvalidConfig("Core ML model unavailable".into()))?;
        let mut dsp = DfDspState::new(48_000, 960, 480, ERB, 2);
        dsp.init_norm_states(DF);
        Ok(Self {
            handle,
            cpu_only,
            dsp,
            history: (0..ORDER)
                .map(|_| vec![Complex32::default(); BINS])
                .collect(),
            current: vec![Complex32::default(); BINS],
            enhanced: vec![Complex32::default(); BINS],
            erb: [0.0; ERB * HISTORY],
            spec: [0.0; DF * HISTORY * 2],
            mask: [0.0; ERB],
            tap_major: [0.0; DF * ORDER * 2],
            freq_major: [0.0; DF * ORDER * 2],
            warm: 0,
            alpha: calc_norm_alpha(48_000, 480, 1.0),
        })
    }
}
impl Drop for CoreMlEngine {
    fn drop(&mut self) {
        unsafe { flspeak_df3_coreml_destroy(self.handle.as_ptr()) }
    }
}
impl DenoiseBackend for CoreMlEngine {
    fn is_coreml(&self) -> bool {
        true
    }
    fn can_retry_cpu(&self) -> bool {
        !self.cpu_only
    }
    fn warmup_subframes(&self) -> usize {
        LOOKAHEAD + 1
    }
    fn process_subframe(
        &mut self,
        input: &[f32],
        output: &mut [f32],
        _stage: DenoiseStage,
    ) -> Result<f32, DenoiseError> {
        if input.len() != DF3_HOP_SAMPLES || output.len() != DF3_HOP_SAMPLES {
            return Err(DenoiseError::InvalidSubframeLength {
                in_len: input.len(),
                out_len: output.len(),
                expected: DF3_HOP_SAMPLES,
            });
        }
        self.dsp.analysis(input, &mut self.current)?;
        self.history.rotate_left(1);
        self.history[ORDER - 1].copy_from_slice(&self.current);
        self.erb.copy_within(ERB.., 0);
        self.dsp.feat_erb(
            &self.current,
            self.alpha,
            &mut self.erb[ERB * (HISTORY - 1)..],
        );
        let (re, im) = self.spec.split_at_mut(DF * HISTORY);
        re.copy_within(DF.., 0);
        im.copy_within(DF.., 0);
        self.dsp.feat_cplx(
            &self.current[..DF],
            self.alpha,
            &mut re[DF * (HISTORY - 1)..],
            &mut im[DF * (HISTORY - 1)..],
        );
        if self.warm < LOOKAHEAD {
            self.warm += 1;
            output.fill(0.0);
            return Ok(f32::NAN);
        }
        let mut lsnr = f32::NAN;
        let result = unsafe {
            flspeak_df3_coreml_process(
                self.handle.as_ptr(),
                self.erb.as_ptr(),
                self.spec.as_ptr(),
                self.mask.as_mut_ptr(),
                self.tap_major.as_mut_ptr(),
                &mut lsnr,
            )
        };
        if result != 0
            || self
                .mask
                .iter()
                .chain(self.tap_major.iter())
                .any(|x| !x.is_finite())
        {
            return Err(DenoiseError::InvalidConfig(
                "Core ML streaming prediction failed".into(),
            ));
        }
        self.enhanced
            .copy_from_slice(&self.history[ORDER - LOOKAHEAD - 1]);
        self.dsp
            .apply_high_band_mask(&mut self.enhanced, &self.mask, DF);
        // Published graph outputs [tap, frequency, complex]; Rust DSP expects [frequency,tap,complex].
        for t in 0..ORDER {
            for f in 0..DF {
                let src = (t * DF + f) * 2;
                let dst = (f * ORDER + t) * 2;
                self.freq_major[dst..dst + 2].copy_from_slice(&self.tap_major[src..src + 2]);
            }
        }
        apply_deep_filter(
            &self.history,
            &self.freq_major,
            DF,
            ORDER,
            &mut self.enhanced,
        )?;
        self.dsp.synthesis(&mut self.enhanced, output)?;
        Ok(if lsnr.is_finite() {
            lsnr.clamp(-15.0, 35.0)
        } else {
            f32::NAN
        })
    }
    fn reset_df_decoder(&mut self) -> Result<(), DenoiseError> {
        self.reset_all()
    }
    fn reset_all(&mut self) -> Result<(), DenoiseError> {
        unsafe { flspeak_df3_coreml_reset(self.handle.as_ptr()) };
        self.dsp.reset();
        self.dsp.init_norm_states(DF);
        self.history
            .iter_mut()
            .for_each(|frame| frame.fill(Complex32::default()));
        self.current.fill(Complex32::default());
        self.enhanced.fill(Complex32::default());
        self.erb.fill(0.0);
        self.spec.fill(0.0);
        self.warm = 0;
        Ok(())
    }
}
