//! FlSpeak 官方可选云图床客户端：客户端 WebP 压缩、EXIF 剥离、无重定向上传与额度查询。

use std::io::Cursor;
use std::net::IpAddr;
use std::sync::OnceLock;
use std::time::{Duration, Instant};

use async_trait::async_trait;
use image::codecs::gif::GifDecoder;
use image::imageops::FilterType;
use image::metadata::Orientation;
use image::{
    AnimationDecoder, DynamicImage, GenericImageView, ImageDecoder, ImageFormat, ImageReader,
    Limits,
};
use parking_lot::Mutex;
use reqwest::header::{AUTHORIZATION, CONTENT_LENGTH, CONTENT_TYPE};
use reqwest::redirect::Policy;
use reqwest::{Client, Response, StatusCode, Url};
use serde::{Deserialize, Serialize};
use zenwebp::{EncodeRequest, LossyConfig, PixelLayout};

use super::channel_images::raster_image_format;
use super::image_upload::ImageUploader;
use super::images::MAX_IMAGE_BYTES;
use super::progress::{ProgressCallback, chunked_upload_body};
use crate::SessionError;

/// 云图床单张上传成品及动态图透传上限（5 MiB）。
pub const CLOUD_MAX_IMAGE_BYTES: usize = 5 * 1024 * 1024;
/// 云图床单张缩略图上限（256 KiB）。
pub const CLOUD_MAX_THUMB_BYTES: usize = 256 * 1024;
/// 云图床常规比例静态图片压缩后的最大边长（像素）。
pub const CLOUD_MAX_EDGE_PX: u32 = 2048;
/// 云图床静态图片缩略图最大边长（像素）。
pub const CLOUD_THUMB_MAX_EDGE_PX: u32 = 640;
/// 判定为长图/全景图的高宽比阈值。
pub const CLOUD_LONG_IMAGE_ASPECT_RATIO: f64 = 2.5;
/// 长图/全景图短边上限（像素）。
pub const CLOUD_LONG_IMAGE_MAX_SHORT_EDGE_PX: u32 = 1440;
/// 长图/全景图总像素预算上限（约 4.2MP）。
pub const CLOUD_LONG_IMAGE_MAX_PIXELS: u64 = 4_200_000;
/// 云图床静态图片有损 WebP 编码质量。
pub const CLOUD_WEBP_QUALITY: f32 = 80.0;
/// 云图床静态图片缩略图有损 WebP 编码质量。
pub const CLOUD_THUMB_WEBP_QUALITY: f32 = 72.0;
/// 云图床固定 API 源站。
pub const CLOUD_API_ORIGIN: &str = "https://api.146514.xyz";
/// 云图床固定公开图片源站。
pub const CLOUD_PUBLIC_ORIGIN: &str = "https://i.146514.xyz";

const UPLOAD_TIMEOUT: Duration = Duration::from_secs(60);
const QUOTA_TIMEOUT: Duration = Duration::from_secs(15);
const POOL_IDLE_TIMEOUT: Duration = Duration::from_secs(90);
const MAX_API_RESPONSE_BYTES: usize = 64 * 1024;
const MAX_DECODE_DIMENSION: u32 = 16_384;
const MAX_DECODE_ALLOC_BYTES: u64 = 256 * 1024 * 1024;
const MAX_CDK_LEN: usize = 128;

/// 云图床兑换码状态与滚动配额快照。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct CloudQuotaStatus {
    pub status: String,
    pub expires_at: u64,
    pub period_resets_at: u64,
    pub monthly_quota_bytes: u64,
    pub used_bytes: u64,
    pub max_single_bytes: u64,
    #[serde(default)]
    pub daily_ip_used: u32,
    #[serde(default)]
    pub daily_ip_limit: u32,
    #[serde(default)]
    pub daily_ip_resets_at: u64,
}

/// 单次云图床上传成功后服务端附带的滚动配额快照（供 85% 预警使用）。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct CloudUploadQuotaSnapshot {
    pub used_bytes: u64,
    pub monthly_quota_bytes: u64,
    pub period_resets_at: u64,
    #[serde(default)]
    pub daily_ip_used: u32,
    #[serde(default)]
    pub daily_ip_limit: u32,
    #[serde(default)]
    pub daily_ip_resets_at: u64,
}

/// 云图床上传结果：公开图片地址与可选最新配额快照。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CloudUploadResult {
    pub url: String,
    pub quota: Option<CloudUploadQuotaSnapshot>,
}

#[derive(Debug, Deserialize)]
struct UploadResponse {
    url: String,
    #[serde(default)]
    quota: Option<CloudUploadQuotaSnapshot>,
}

#[derive(Debug, Deserialize)]
struct CloudErrorResponse {
    #[serde(default)]
    code: String,
    #[serde(default)]
    max_bytes: Option<u64>,
    #[serde(default)]
    period_resets_at: Option<u64>,
    #[serde(default)]
    daily_ip_resets_at: Option<u64>,
}

/// FlSpeak 官方可选云图床上传器；`Debug` 输出脱敏兑换码以防误入日志。
#[derive(Clone)]
pub struct CloudImageUploader {
    pub cdk: String,
}

impl std::fmt::Debug for CloudImageUploader {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        let redacted = if self.cdk.trim().is_empty() {
            ""
        } else {
            "[redacted]"
        };
        f.debug_struct("CloudImageUploader")
            .field("cdk", &redacted)
            .finish()
    }
}

#[async_trait]
impl ImageUploader for CloudImageUploader {
    async fn upload(&self, bytes: Vec<u8>) -> Result<String, SessionError> {
        upload_cloud_image(&self.cdk, bytes).await
    }
}

fn decode_limits() -> Limits {
    let mut limits = Limits::default();
    limits.max_image_width = Some(MAX_DECODE_DIMENSION);
    limits.max_image_height = Some(MAX_DECODE_DIMENSION);
    limits.max_alloc = Some(MAX_DECODE_ALLOC_BYTES);
    limits
}

fn is_animated_webp(bytes: &[u8]) -> bool {
    if bytes.len() < 12 || &bytes[..4] != b"RIFF" || &bytes[8..12] != b"WEBP" {
        return false;
    }
    let mut offset = 12usize;
    while let Some(header_end) = offset.checked_add(8) {
        if header_end > bytes.len() {
            break;
        }
        let fourcc = &bytes[offset..offset + 4];
        let chunk_size = u32::from_le_bytes([
            bytes[offset + 4],
            bytes[offset + 5],
            bytes[offset + 6],
            bytes[offset + 7],
        ]) as usize;
        let Some(payload_end) = header_end.checked_add(chunk_size) else {
            break;
        };
        if payload_end > bytes.len() {
            break;
        }
        if fourcc == b"ANIM" {
            return true;
        }
        if fourcc == b"VP8X" && chunk_size >= 1 && (bytes[header_end] & 0x02) != 0 {
            return true;
        }
        let padded = chunk_size.saturating_add(chunk_size & 1);
        offset = match header_end.checked_add(padded) {
            Some(next) => next,
            None => break,
        };
    }
    false
}

fn is_animated_gif(bytes: &[u8]) -> Result<bool, SessionError> {
    let mut decoder =
        GifDecoder::new(Cursor::new(bytes)).map_err(|_| SessionError::ImageUnsupportedFormat)?;
    decoder
        .set_limits(decode_limits())
        .map_err(|_| SessionError::ImageUnsupportedFormat)?;
    if decoder.total_bytes() > MAX_DECODE_ALLOC_BYTES {
        return Err(SessionError::ImageUnsupportedFormat);
    }
    let mut frames = decoder.into_frames();
    match frames.next() {
        Some(Ok(_)) => {}
        _ => return Err(SessionError::ImageUnsupportedFormat),
    }
    Ok(matches!(frames.next(), Some(Ok(_))))
}

/// 计算静态图缩放目标边界：常规图限制长边至 `CLOUD_MAX_EDGE_PX`，
/// 高宽比超过 `CLOUD_LONG_IMAGE_ASPECT_RATIO` 的长图/全景图按短边与总像素预算保护清晰度。
fn cloud_target_bounds(width: u32, height: u32) -> Option<(u32, u32)> {
    let short = width.min(height);
    let long = width.max(height);
    if short == 0 {
        return None;
    }
    let is_long_image = (long as f64) > (short as f64) * CLOUD_LONG_IMAGE_ASPECT_RATIO;
    if !is_long_image {
        if long <= CLOUD_MAX_EDGE_PX {
            return None;
        }
        return Some((CLOUD_MAX_EDGE_PX, CLOUD_MAX_EDGE_PX));
    }

    let short_scale = if short > CLOUD_LONG_IMAGE_MAX_SHORT_EDGE_PX {
        f64::from(CLOUD_LONG_IMAGE_MAX_SHORT_EDGE_PX) / f64::from(short)
    } else {
        1.0
    };
    let total_pixels = u64::from(width).saturating_mul(u64::from(height));
    let pixel_scale = if total_pixels > CLOUD_LONG_IMAGE_MAX_PIXELS {
        (CLOUD_LONG_IMAGE_MAX_PIXELS as f64 / total_pixels as f64).sqrt()
    } else {
        1.0
    };
    let scale = short_scale.min(pixel_scale);
    if scale >= 1.0 {
        return None;
    }
    let mut target_w = ((f64::from(width) * scale).floor() as u32).max(1);
    let mut target_h = ((f64::from(height) * scale).floor() as u32).max(1);
    if target_w.min(target_h) > CLOUD_LONG_IMAGE_MAX_SHORT_EDGE_PX {
        if target_w <= target_h {
            target_w = CLOUD_LONG_IMAGE_MAX_SHORT_EDGE_PX;
        } else {
            target_h = CLOUD_LONG_IMAGE_MAX_SHORT_EDGE_PX;
        }
    }
    Some((target_w, target_h))
}

/// 云图床预处理产物：主图字节、MIME 与可选 WebP 缩略图字节。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PreparedCloudImage {
    pub bytes: Vec<u8>,
    pub mime: &'static str,
    pub thumb_bytes: Option<Vec<u8>>,
}

/// 校验候选缩略图是否值得伴随主图上传：非空、不超过 256 KiB 且严格小于主图体积。
fn select_usable_thumb(candidate: Vec<u8>, main_len: usize) -> Option<Vec<u8>> {
    if candidate.is_empty()
        || candidate.len() > CLOUD_MAX_THUMB_BYTES
        || candidate.len() >= main_len
    {
        return None;
    }
    Some(candidate)
}

fn encode_dynamic_image_webp(img: &DynamicImage, quality: f32) -> Result<Vec<u8>, SessionError> {
    let config = LossyConfig::new().with_quality(quality);
    // 不向 EncodeRequest 传入 EXIF/XMP/IPTC/ICC，确保所有嵌入元数据被彻底剥离。
    if img.color().has_alpha() {
        let rgba = img.to_rgba8();
        let (ew, eh) = rgba.dimensions();
        EncodeRequest::lossy(&config, rgba.as_raw(), PixelLayout::Rgba8, ew, eh).encode()
    } else {
        let rgb = img.to_rgb8();
        let (ew, eh) = rgb.dimensions();
        EncodeRequest::lossy(&config, rgb.as_raw(), PixelLayout::Rgb8, ew, eh).encode()
    }
    .map_err(|err| SessionError::Transfer(format!("cloud image encode failed: {err}")))
}

/// 在阻塞线程池外执行的纯客户端预处理：魔数白名单校验、动图透传或静图旋转/缩放/EXIF 剥离、
/// WebP 编码；当 `generate_thumb` 为真时对长边超过 640px 的静态图顺手生成 WebP 缩略图。
fn prepare_cloud_image_inner(
    bytes: Vec<u8>,
    generate_thumb: bool,
) -> Result<PreparedCloudImage, SessionError> {
    if bytes.len() > MAX_IMAGE_BYTES {
        return Err(SessionError::ImageTooLarge {
            max_bytes: MAX_IMAGE_BYTES as u64,
        });
    }
    let (mime, _) = raster_image_format(&bytes).ok_or(SessionError::ImageUnsupportedFormat)?;

    if mime == "image/gif" && is_animated_gif(&bytes)? {
        if bytes.len() > CLOUD_MAX_IMAGE_BYTES {
            return Err(SessionError::ImageTooLarge {
                max_bytes: CLOUD_MAX_IMAGE_BYTES as u64,
            });
        }
        return Ok(PreparedCloudImage {
            bytes,
            mime: "image/gif",
            thumb_bytes: None,
        });
    }

    if mime == "image/webp" && is_animated_webp(&bytes) {
        if bytes.len() > CLOUD_MAX_IMAGE_BYTES {
            return Err(SessionError::ImageTooLarge {
                max_bytes: CLOUD_MAX_IMAGE_BYTES as u64,
            });
        }
        return Ok(PreparedCloudImage {
            bytes,
            mime: "image/webp",
            thumb_bytes: None,
        });
    }

    let format = match mime {
        "image/png" => ImageFormat::Png,
        "image/jpeg" => ImageFormat::Jpeg,
        "image/gif" => ImageFormat::Gif,
        "image/webp" => ImageFormat::WebP,
        _ => return Err(SessionError::ImageUnsupportedFormat),
    };

    let mut reader = ImageReader::with_format(Cursor::new(&bytes), format);
    reader.limits(decode_limits());
    let mut decoder = reader
        .into_decoder()
        .map_err(|_| SessionError::ImageUnsupportedFormat)?;
    if decoder.total_bytes() > MAX_DECODE_ALLOC_BYTES {
        return Err(SessionError::ImageUnsupportedFormat);
    }
    // 在解码消费 decoder 并丢弃全部元数据前先读取 EXIF 方向，再对像素矩阵原地矫正。
    let orientation = decoder.orientation().unwrap_or(Orientation::NoTransforms);
    let mut img =
        DynamicImage::from_decoder(decoder).map_err(|_| SessionError::ImageUnsupportedFormat)?;
    img.apply_orientation(orientation);

    let (w, h) = img.dimensions();
    if w == 0 || h == 0 {
        return Err(SessionError::ImageUnsupportedFormat);
    }
    let img = if let Some((max_w, max_h)) = cloud_target_bounds(w, h) {
        img.resize(max_w, max_h, FilterType::CatmullRom)
    } else {
        img
    };

    let encoded = encode_dynamic_image_webp(&img, CLOUD_WEBP_QUALITY)?;
    if encoded.len() > CLOUD_MAX_IMAGE_BYTES {
        return Err(SessionError::ImageTooLarge {
            max_bytes: CLOUD_MAX_IMAGE_BYTES as u64,
        });
    }

    let (mw, mh) = img.dimensions();
    let thumb_bytes = if generate_thumb && mw.max(mh) > CLOUD_THUMB_MAX_EDGE_PX {
        let thumb_img = img.resize(
            CLOUD_THUMB_MAX_EDGE_PX,
            CLOUD_THUMB_MAX_EDGE_PX,
            FilterType::CatmullRom,
        );
        encode_dynamic_image_webp(&thumb_img, CLOUD_THUMB_WEBP_QUALITY)
            .inspect_err(|err| {
                tracing::warn!(
                    target: "session",
                    error = %err,
                    "cloud thumbnail encode failed; uploading without thumbnail"
                );
            })
            .ok()
            .and_then(|candidate| select_usable_thumb(candidate, encoded.len()))
    } else {
        None
    };

    Ok(PreparedCloudImage {
        bytes: encoded,
        mime: "image/webp",
        thumb_bytes,
    })
}

/// 在阻塞线程池外执行的纯客户端预处理：生成主图并在静态大图上顺手生成 WebP 缩略图。
pub fn prepare_cloud_image_with_thumb(bytes: Vec<u8>) -> Result<PreparedCloudImage, SessionError> {
    prepare_cloud_image_inner(bytes, true)
}

/// 在阻塞线程池外执行的纯客户端预处理（仅返回主图字节与 MIME，跳过缩略图编码）。
pub fn prepare_cloud_image(bytes: Vec<u8>) -> Result<(Vec<u8>, &'static str), SessionError> {
    let prepared = prepare_cloud_image_inner(bytes, false)?;
    Ok((prepared.bytes, prepared.mime))
}

fn normalize_cdk(raw: &str) -> Result<String, SessionError> {
    let trimmed = raw.trim();
    if trimmed.is_empty()
        || trimmed.len() > MAX_CDK_LEN
        || !trimmed.bytes().all(|b| b.is_ascii_graphic())
    {
        return Err(SessionError::CloudCdkInvalid);
    }
    Ok(trimmed.to_owned())
}

fn parse_api_endpoint(api_origin: &str, path: &str) -> Result<(Url, String), SessionError> {
    let mut base = Url::parse(api_origin.trim())
        .map_err(|_| SessionError::Transfer("invalid cloud image API origin".into()))?;
    let host = base
        .host_str()
        .ok_or_else(|| SessionError::Transfer("cloud image API hostname is missing".into()))?
        .to_owned();
    let normalized = server::normalize_host(&host);
    if normalized.is_empty() {
        return Err(SessionError::Transfer(
            "cloud image API hostname is missing".into(),
        ));
    }
    let loopback = normalized == "localhost"
        || normalized
            .parse::<IpAddr>()
            .is_ok_and(|ip| ip.is_loopback());
    if base.scheme() != "https" && !(base.scheme() == "http" && loopback) {
        return Err(SessionError::Transfer(
            "cloud image API origin must use HTTPS".into(),
        ));
    }
    if !base.username().is_empty()
        || base.password().is_some()
        || base.query().is_some()
        || base.fragment().is_some()
    {
        return Err(SessionError::Transfer(
            "cloud image API origin must not contain credentials, query, or fragment".into(),
        ));
    }
    base.set_path(path);
    Ok((base, host))
}

static CLOUD_UPLOAD_CLIENT_CACHE: OnceLock<Mutex<Option<(crate::proxy::ProxyConfig, Client)>>> =
    OnceLock::new();
static CLOUD_QUOTA_CLIENT_CACHE: OnceLock<Mutex<Option<(crate::proxy::ProxyConfig, Client)>>> =
    OnceLock::new();

fn build_cloud_client(
    cache: &'static OnceLock<Mutex<Option<(crate::proxy::ProxyConfig, Client)>>>,
    timeout: Duration,
) -> Result<Client, SessionError> {
    let config = crate::proxy::snapshot();
    let slot = cache.get_or_init(|| Mutex::new(None));
    {
        let guard = slot.lock();
        if let Some((cached_config, client)) = guard.as_ref()
            && cached_config == &config
        {
            return Ok(client.clone());
        }
    }
    let builder = crate::proxy::apply(
        Client::builder()
            .redirect(Policy::none())
            .pool_idle_timeout(POOL_IDLE_TIMEOUT)
            .timeout(timeout),
        &config,
    );
    let client = builder
        .build()
        .map_err(|err| SessionError::Transfer(format!("cloud image client failed: {err}")))?;
    *slot.lock() = Some((config, client.clone()));
    Ok(client)
}

async fn read_limited_body(mut response: Response, limit: usize) -> Result<Vec<u8>, SessionError> {
    let mut bytes = Vec::new();
    while let Some(chunk) = response
        .chunk()
        .await
        .map_err(|_| SessionError::Transfer("cloud image response read failed".into()))?
    {
        if bytes.len().saturating_add(chunk.len()) > limit {
            return Err(SessionError::Transfer(
                "cloud image response exceeds size limit".into(),
            ));
        }
        bytes.extend_from_slice(&chunk);
    }
    Ok(bytes)
}

fn map_cloud_error(status: StatusCode, body: &[u8]) -> (SessionError, &'static str) {
    let parsed = serde_json::from_slice::<CloudErrorResponse>(body).ok();
    if let Some(ref info) = parsed {
        match info.code.as_str() {
            "CDK_INVALID" => return (SessionError::CloudCdkInvalid, "cdk_invalid"),
            "CDK_EXPIRED" => return (SessionError::CloudCdkExpired, "cdk_expired"),
            "CDK_BLOCKED" => return (SessionError::CloudCdkBlocked, "cdk_blocked"),
            "CONTENT_BLOCKED" => return (SessionError::CloudContentBlocked, "content_blocked"),
            "IMAGE_TOO_LARGE" => {
                return (
                    SessionError::ImageTooLarge {
                        max_bytes: info.max_bytes.unwrap_or(CLOUD_MAX_IMAGE_BYTES as u64),
                    },
                    "image_too_large",
                );
            }
            "THUMB_TOO_LARGE" => {
                return (
                    SessionError::ImageTooLarge {
                        max_bytes: info.max_bytes.unwrap_or(CLOUD_MAX_THUMB_BYTES as u64),
                    },
                    "thumb_too_large",
                );
            }
            "UNSUPPORTED_FORMAT" => {
                return (SessionError::ImageUnsupportedFormat, "unsupported_format");
            }
            "QUOTA_EXCEEDED" => {
                return (
                    SessionError::CloudQuotaExceeded {
                        resets_at: info.period_resets_at,
                    },
                    "quota_exceeded",
                );
            }
            "DAILY_IP_LIMIT" => {
                return (
                    SessionError::CloudDailyIpLimit {
                        resets_at: info.daily_ip_resets_at,
                    },
                    "daily_ip_limit",
                );
            }
            _ => {}
        }
    }
    match status {
        StatusCode::UNAUTHORIZED => (SessionError::CloudCdkInvalid, "cdk_invalid"),
        StatusCode::PAYMENT_REQUIRED => (SessionError::CloudCdkExpired, "cdk_expired"),
        StatusCode::FORBIDDEN => (SessionError::CloudCdkBlocked, "cdk_blocked"),
        StatusCode::PAYLOAD_TOO_LARGE => (
            SessionError::ImageTooLarge {
                max_bytes: parsed
                    .and_then(|p| p.max_bytes)
                    .unwrap_or(CLOUD_MAX_IMAGE_BYTES as u64),
            },
            "image_too_large",
        ),
        StatusCode::UNSUPPORTED_MEDIA_TYPE => {
            (SessionError::ImageUnsupportedFormat, "unsupported_format")
        }
        StatusCode::TOO_MANY_REQUESTS => (
            SessionError::CloudQuotaExceeded {
                resets_at: parsed.and_then(|p| p.period_resets_at),
            },
            "quota_exceeded",
        ),
        _ => (
            SessionError::Transfer(format!(
                "cloud image host returned HTTP {}",
                status.as_u16()
            )),
            "http_error",
        ),
    }
}

/// 严格校验云图床返回的公开图片地址：精确匹配协议/主机/端口，禁止凭据/查询串/片段与路径穿越。
pub fn validate_cloud_public_url(
    raw: &str,
    expected_public_origin: &str,
) -> Result<String, SessionError> {
    let trimmed = raw.trim();
    let expected = Url::parse(expected_public_origin.trim())
        .map_err(|_| SessionError::Transfer("invalid cloud image public origin".into()))?;
    let expected_host = expected
        .host_str()
        .ok_or_else(|| SessionError::Transfer("cloud image public host is missing".into()))?;
    let url = Url::parse(trimmed)
        .map_err(|_| SessionError::Transfer("cloud image host returned an invalid URL".into()))?;

    if url.scheme() != expected.scheme() {
        return Err(SessionError::Transfer(
            "cloud image URL scheme mismatch".into(),
        ));
    }
    if !url.username().is_empty() || url.password().is_some() {
        return Err(SessionError::Transfer(
            "cloud image URL must not contain credentials".into(),
        ));
    }
    if url.query().is_some() || url.fragment().is_some() {
        return Err(SessionError::Transfer(
            "cloud image URL must not contain query or fragment".into(),
        ));
    }
    let actual_host = url
        .host_str()
        .ok_or_else(|| SessionError::Transfer("cloud image URL hostname is missing".into()))?;
    // 使用大小写不敏感精确比较，同时拒绝末尾点号或相似子域/前缀域名。
    if !actual_host.eq_ignore_ascii_case(expected_host) {
        return Err(SessionError::Transfer(
            "cloud image URL host mismatch".into(),
        ));
    }
    if url.port_or_known_default() != expected.port_or_known_default() {
        return Err(SessionError::Transfer(
            "cloud image URL port mismatch".into(),
        ));
    }

    // Url::parse 会先折叠 `.` / `..` 路径段，因此在校验前必须同时扫描原始路径文本。
    let Some(after_scheme) = trimmed.split_once("://").map(|(_, rest)| rest) else {
        return Err(SessionError::Transfer(
            "cloud image URL scheme mismatch".into(),
        ));
    };
    let Some(raw_path_idx) = after_scheme.find(['/', '\\']) else {
        return Err(SessionError::Transfer(
            "cloud image URL path is invalid".into(),
        ));
    };
    let raw_path = &after_scheme[raw_path_idx..];
    let raw_path_lower = raw_path.to_ascii_lowercase();
    if raw_path.contains('\\')
        || raw_path_lower.contains("%2f")
        || raw_path_lower.contains("%5c")
        || raw_path_lower.contains("%00")
        || raw_path_lower.contains("%2e")
        || raw_path[1..]
            .split('/')
            .any(|seg| seg.is_empty() || seg == "." || seg == "..")
    {
        return Err(SessionError::Transfer(
            "cloud image URL path is invalid".into(),
        ));
    }

    let path = url.path();
    if !path.starts_with('/') || path.len() <= 1 || path.ends_with('/') {
        return Err(SessionError::Transfer(
            "cloud image URL path is invalid".into(),
        ));
    }
    let lower_path = path.to_ascii_lowercase();
    if path.contains('\\')
        || lower_path.contains("%2f")
        || lower_path.contains("%5c")
        || lower_path.contains("%00")
        || lower_path.contains("%2e")
    {
        return Err(SessionError::Transfer(
            "cloud image URL path is invalid".into(),
        ));
    }
    let segments: Vec<&str> = path[1..].split('/').collect();
    if segments.is_empty() {
        return Err(SessionError::Transfer(
            "cloud image URL path is invalid".into(),
        ));
    }
    for segment in &segments {
        if segment.is_empty()
            || *segment == "."
            || *segment == ".."
            || !segment
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_' | b'.'))
        {
            return Err(SessionError::Transfer(
                "cloud image URL path is invalid".into(),
            ));
        }
    }
    let Some(filename) = segments.last() else {
        return Err(SessionError::Transfer(
            "cloud image URL path is invalid".into(),
        ));
    };
    let lower_name = filename.to_ascii_lowercase();
    let valid_ext = lower_name.ends_with(".webp")
        || lower_name.ends_with(".gif")
        || lower_name.ends_with(".png")
        || lower_name.ends_with(".jpg")
        || lower_name.ends_with(".jpeg");
    if !valid_ext || filename.starts_with('.') {
        return Err(SessionError::Transfer(
            "cloud image URL must reference a supported image file".into(),
        ));
    }

    Ok(url.to_string())
}

/// 仅当 URL 通过云图床源站严格校验且路径满足 `/<YYYYMM>/p_<32hex>.<ext>` 时，
/// 推导出配对缩略图 URL `/<YYYYMM>/t_<32hex>.webp`；其余地址返回 `None`。
pub fn derive_cloud_thumbnail_url(raw: &str, expected_public_origin: &str) -> Option<String> {
    let validated = validate_cloud_public_url(raw, expected_public_origin).ok()?;
    let mut parsed = Url::parse(&validated).ok()?;
    let path = parsed.path();
    let mut segments = path.strip_prefix('/')?.split('/');
    let ym = segments.next()?;
    let filename = segments.next()?;
    if segments.next().is_some() {
        return None;
    }
    if ym.len() != 6 || !ym.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    let rest = filename.strip_prefix("p_")?;
    let (id, ext) = rest.split_once('.')?;
    if id.len() != 32
        || !id.bytes().all(|b| b.is_ascii_hexdigit())
        || !matches!(
            ext.to_ascii_lowercase().as_str(),
            "webp" | "png" | "jpg" | "jpeg" | "gif"
        )
    {
        return None;
    }
    let thumb_path = format!("/{ym}/t_{}.webp", id.to_ascii_lowercase());
    parsed.set_path(&thumb_path);
    Some(parsed.to_string())
}

fn build_multipart_upload_body(
    main_bytes: &[u8],
    main_mime: &str,
    thumb_bytes: &[u8],
) -> (Vec<u8>, String) {
    let boundary = format!("----flspeak-boundary-{:032x}", rand::random::<u128>());
    let main_ext = match main_mime {
        "image/png" => "png",
        "image/jpeg" => "jpg",
        "image/gif" => "gif",
        _ => "webp",
    };
    let mut out = Vec::with_capacity(main_bytes.len() + thumb_bytes.len() + 512);
    out.extend_from_slice(
        format!(
            "--{boundary}\r\nContent-Disposition: form-data; name=\"image\"; filename=\"image.{main_ext}\"\r\nContent-Type: {main_mime}\r\n\r\n"
        )
        .as_bytes(),
    );
    out.extend_from_slice(main_bytes);
    out.extend_from_slice(
        format!(
            "\r\n--{boundary}\r\nContent-Disposition: form-data; name=\"thumb\"; filename=\"thumb.webp\"\r\nContent-Type: image/webp\r\n\r\n"
        )
        .as_bytes(),
    );
    out.extend_from_slice(thumb_bytes);
    out.extend_from_slice(format!("\r\n--{boundary}--\r\n").as_bytes());
    (out, format!("multipart/form-data; boundary={boundary}"))
}

fn seed_cloud_upload_cache_with(
    seed: impl Fn(&str, Vec<u8>),
    validated_main_url: &str,
    public_origin: &str,
    main_bytes: Vec<u8>,
    thumb_bytes: Option<Vec<u8>>,
) {
    seed(validated_main_url, main_bytes);
    if let Some(thumb) = thumb_bytes
        && let Some(thumb_url) = derive_cloud_thumbnail_url(validated_main_url, public_origin)
    {
        seed(&thumb_url, thumb);
    }
}

/// 使用官方云图床固定源站预处理并上传图片，返回校验后的公开访问地址。
pub async fn upload_cloud_image(cdk: &str, bytes: Vec<u8>) -> Result<String, SessionError> {
    upload_cloud_image_with_progress(cdk, bytes, None).await
}

/// 使用官方云图床固定源站预处理并上传图片，并推送上传进度。
pub async fn upload_cloud_image_with_progress(
    cdk: &str,
    bytes: Vec<u8>,
    on_progress: Option<ProgressCallback>,
) -> Result<String, SessionError> {
    upload_cloud_image_result_with_progress(cdk, bytes, on_progress)
        .await
        .map(|result| result.url)
}

/// 使用官方云图床固定源站预处理并上传图片，返回公开地址与服务端附带的最新配额快照。
pub async fn upload_cloud_image_result_with_progress(
    cdk: &str,
    bytes: Vec<u8>,
    on_progress: Option<ProgressCallback>,
) -> Result<CloudUploadResult, SessionError> {
    upload_cloud_image_result_at(
        CLOUD_API_ORIGIN,
        CLOUD_PUBLIC_ORIGIN,
        cdk,
        bytes,
        on_progress,
    )
    .await
}

async fn upload_cloud_image_result_at(
    api_origin: &str,
    public_origin: &str,
    cdk: &str,
    bytes: Vec<u8>,
    on_progress: Option<ProgressCallback>,
) -> Result<CloudUploadResult, SessionError> {
    let started = Instant::now();
    let token = normalize_cdk(cdk).inspect_err(|_| {
        tracing::warn!(target: "session", code = "cdk_invalid", "cloud image upload rejected");
    })?;
    let (target_url, host) = parse_api_endpoint(api_origin, "/v1/upload")?;

    if let Some(cb) = &on_progress {
        cb(0, None);
    }

    let prepared = tokio::task::spawn_blocking(move || prepare_cloud_image_with_thumb(bytes))
        .await
        .map_err(|_| SessionError::Transfer("cloud image preparation task failed".into()))?
        .inspect_err(|err| {
            let code = match err {
                SessionError::ImageTooLarge { .. } => "image_too_large",
                SessionError::ImageUnsupportedFormat => "unsupported_format",
                _ => "prepare_failed",
            };
            tracing::warn!(
                target: "session",
                host = %host,
                code,
                "cloud image preparation rejected"
            );
        })?;
    let mime = prepared.mime;
    let main_size = prepared.bytes.len();
    let thumb_size = prepared.thumb_bytes.as_ref().map_or(0, Vec::len);
    let client = build_cloud_client(&CLOUD_UPLOAD_CLIENT_CACHE, UPLOAD_TIMEOUT)?;

    let (request_builder, upload_bytes, content_type) = match prepared.thumb_bytes.as_deref() {
        Some(thumb) => {
            let (multipart_bytes, multipart_ct) =
                build_multipart_upload_body(&prepared.bytes, mime, thumb);
            (client.post(target_url), multipart_bytes, multipart_ct)
        }
        None => (
            client.put(target_url),
            prepared.bytes.clone(),
            mime.to_owned(),
        ),
    };
    let (body, total) = chunked_upload_body(upload_bytes, on_progress);

    tracing::info!(
        target: "session",
        host = %host,
        mime,
        bytes = main_size,
        thumb_bytes = thumb_size,
        "cloud image upload started"
    );
    let response = request_builder
        .header(AUTHORIZATION, format!("Bearer {token}"))
        .header(CONTENT_TYPE, content_type)
        .header(CONTENT_LENGTH, total.to_string())
        .body(body)
        .send()
        .await
        .map_err(|err| {
            // 不记录 reqwest 错误文本，避免带出 URL 或请求上下文。
            tracing::warn!(
                target: "session",
                host = %host,
                bytes = main_size,
                thumb_bytes = thumb_size,
                timeout = err.is_timeout(),
                connect = err.is_connect(),
                elapsed_ms = started.elapsed().as_millis() as u64,
                "cloud image upload request failed"
            );
            SessionError::Transfer("cloud image upload request failed".into())
        })?;

    let status = response.status();
    if status.is_redirection() {
        tracing::warn!(
            target: "session",
            host = %host,
            status = status.as_u16(),
            code = "redirect_rejected",
            elapsed_ms = started.elapsed().as_millis() as u64,
            "cloud image host returned a redirect"
        );
        return Err(SessionError::Transfer(
            "cloud image host returned a redirect".into(),
        ));
    }

    let body = read_limited_body(response, MAX_API_RESPONSE_BYTES).await?;
    if !status.is_success() {
        let (err, code) = map_cloud_error(status, &body);
        tracing::warn!(
            target: "session",
            host = %host,
            status = status.as_u16(),
            code,
            elapsed_ms = started.elapsed().as_millis() as u64,
            "cloud image upload rejected by host"
        );
        return Err(err);
    }

    let parsed: UploadResponse = serde_json::from_slice(&body)
        .map_err(|_| SessionError::Transfer("invalid cloud image upload response".into()))?;
    let validated = validate_cloud_public_url(&parsed.url, public_origin).inspect_err(|_| {
        tracing::warn!(
            target: "session",
            host = %host,
            code = "invalid_public_url",
            "cloud image host returned an unexpected public URL"
        );
    })?;
    seed_cloud_upload_cache_with(
        super::images::seed_remote_image_cache,
        &validated,
        public_origin,
        prepared.bytes,
        prepared.thumb_bytes,
    );
    tracing::info!(
        target: "session",
        host = %host,
        mime,
        bytes = main_size,
        thumb_bytes = thumb_size,
        status = status.as_u16(),
        elapsed_ms = started.elapsed().as_millis() as u64,
        "cloud image upload finished"
    );
    Ok(CloudUploadResult {
        url: validated,
        quota: parsed.quota,
    })
}

/// 查询官方云图床固定源站下兑换码的状态与配额信息。
pub async fn check_cloud_image_quota(cdk: &str) -> Result<CloudQuotaStatus, SessionError> {
    check_cloud_image_quota_at(CLOUD_API_ORIGIN, cdk).await
}

async fn check_cloud_image_quota_at(
    api_origin: &str,
    cdk: &str,
) -> Result<CloudQuotaStatus, SessionError> {
    let started = Instant::now();
    let token = normalize_cdk(cdk).inspect_err(|_| {
        tracing::warn!(target: "session", code = "cdk_invalid", "cloud image quota check rejected");
    })?;
    let (target_url, host) = parse_api_endpoint(api_origin, "/v1/quota")?;
    let client = build_cloud_client(&CLOUD_QUOTA_CLIENT_CACHE, QUOTA_TIMEOUT)?;

    let response = client
        .get(target_url)
        .header(AUTHORIZATION, format!("Bearer {token}"))
        .send()
        .await
        .map_err(|err| {
            tracing::warn!(
                target: "session",
                host = %host,
                timeout = err.is_timeout(),
                connect = err.is_connect(),
                elapsed_ms = started.elapsed().as_millis() as u64,
                "cloud image quota request failed"
            );
            SessionError::Transfer("cloud image quota request failed".into())
        })?;

    let status = response.status();
    if status.is_redirection() {
        tracing::warn!(
            target: "session",
            host = %host,
            status = status.as_u16(),
            code = "redirect_rejected",
            elapsed_ms = started.elapsed().as_millis() as u64,
            "cloud image host returned a redirect"
        );
        return Err(SessionError::Transfer(
            "cloud image host returned a redirect".into(),
        ));
    }

    let body = read_limited_body(response, MAX_API_RESPONSE_BYTES).await?;
    if !status.is_success() {
        let (err, code) = map_cloud_error(status, &body);
        tracing::warn!(
            target: "session",
            host = %host,
            status = status.as_u16(),
            code,
            elapsed_ms = started.elapsed().as_millis() as u64,
            "cloud image quota check rejected by host"
        );
        return Err(err);
    }

    let quota: CloudQuotaStatus = serde_json::from_slice(&body)
        .map_err(|_| SessionError::Transfer("invalid cloud image quota response".into()))?;
    tracing::info!(
        target: "session",
        host = %host,
        quota_status = %quota.status,
        used_bytes = quota.used_bytes,
        monthly_quota_bytes = quota.monthly_quota_bytes,
        elapsed_ms = started.elapsed().as_millis() as u64,
        "cloud image quota check finished"
    );
    Ok(quota)
}

#[cfg(test)]
mod tests {
    use super::*;
    use image::codecs::gif::GifEncoder;
    use image::codecs::jpeg::JpegEncoder;
    use image::codecs::png::PngEncoder;
    use image::{ColorType, Delay, Frame, ImageEncoder, Rgba, RgbaImage};
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;

    fn make_png(width: u32, height: u32, alpha: bool) -> Vec<u8> {
        let mut out = Vec::new();
        let encoder = PngEncoder::new(&mut out);
        if alpha {
            let mut img = RgbaImage::new(width, height);
            for (x, y, pixel) in img.enumerate_pixels_mut() {
                *pixel = Rgba([
                    (x % 255) as u8,
                    (y % 255) as u8,
                    180,
                    if x % 2 == 0 { 128 } else { 255 },
                ]);
            }
            encoder
                .write_image(img.as_raw(), width, height, ColorType::Rgba8.into())
                .unwrap();
        } else {
            let mut raw = Vec::with_capacity((width * height * 3) as usize);
            for y in 0..height {
                for x in 0..width {
                    raw.push(((x * 3 + y) % 255) as u8);
                    raw.push(((y * 5 + x) % 255) as u8);
                    raw.push(((x ^ y) % 255) as u8);
                }
            }
            encoder
                .write_image(&raw, width, height, ColorType::Rgb8.into())
                .unwrap();
        }
        out
    }

    fn make_jpeg_with_exif(width: u32, height: u32, orientation: u16, marker: &[u8]) -> Vec<u8> {
        let mut raw = Vec::with_capacity((width * height * 3) as usize);
        for y in 0..height {
            for x in 0..width {
                raw.push(((x * 40) % 255) as u8);
                raw.push(((y * 60) % 255) as u8);
                raw.push(120);
            }
        }
        let mut jpeg = Vec::new();
        JpegEncoder::new_with_quality(&mut jpeg, 90)
            .encode(&raw, width, height, ColorType::Rgb8.into())
            .unwrap();
        assert_eq!(&jpeg[..2], &[0xFF, 0xD8]);

        // 构造带 Orientation 与 ImageDescription 的小端 TIFF Exif APP1 段。
        let mut tiff = Vec::new();
        tiff.extend_from_slice(b"II");
        tiff.extend_from_slice(&42u16.to_le_bytes());
        tiff.extend_from_slice(&8u32.to_le_bytes());
        tiff.extend_from_slice(&2u16.to_le_bytes());
        // Entry 1: Orientation (0x0112), SHORT (3), count 1, value = orientation.
        tiff.extend_from_slice(&0x0112u16.to_le_bytes());
        tiff.extend_from_slice(&3u16.to_le_bytes());
        tiff.extend_from_slice(&1u32.to_le_bytes());
        tiff.extend_from_slice(&orientation.to_le_bytes());
        tiff.extend_from_slice(&0u16.to_le_bytes());
        // Entry 2: ImageDescription (0x010E), ASCII (2), offset = 8 + 2 + 24 + 4 = 38.
        let desc_len = (marker.len() + 1) as u32;
        tiff.extend_from_slice(&0x010Eu16.to_le_bytes());
        tiff.extend_from_slice(&2u16.to_le_bytes());
        tiff.extend_from_slice(&desc_len.to_le_bytes());
        tiff.extend_from_slice(&38u32.to_le_bytes());
        // Next IFD offset = 0.
        tiff.extend_from_slice(&0u32.to_le_bytes());
        tiff.extend_from_slice(marker);
        tiff.push(0);

        let mut payload = Vec::new();
        payload.extend_from_slice(b"Exif\0\0");
        payload.extend_from_slice(&tiff);
        let seg_len = (payload.len() + 2) as u16;

        let mut out = Vec::with_capacity(jpeg.len() + payload.len() + 4);
        out.extend_from_slice(&jpeg[..2]);
        out.extend_from_slice(&[0xFF, 0xE1]);
        out.extend_from_slice(&seg_len.to_be_bytes());
        out.extend_from_slice(&payload);
        out.extend_from_slice(&jpeg[2..]);
        out
    }

    fn make_gif(frame_count: usize) -> Vec<u8> {
        let mut out = Vec::new();
        {
            let mut encoder = GifEncoder::new(&mut out);
            for i in 0..frame_count {
                let mut img = RgbaImage::new(8, 8);
                let color = if i % 2 == 0 {
                    Rgba([255, 0, 0, 255])
                } else {
                    Rgba([0, 0, 255, 255])
                };
                for pixel in img.pixels_mut() {
                    *pixel = color;
                }
                let frame = Frame::from_parts(img, 0, 0, Delay::from_numer_denom_ms(100, 1));
                encoder.encode_frame(frame).unwrap();
            }
        }
        out
    }

    fn make_animated_webp_fixture(total_len: usize) -> Vec<u8> {
        let mut vp8x_payload = [0u8; 10];
        vp8x_payload[0] = 0x02; // Animation bit.
        let mut anim_payload = [0u8; 6];
        anim_payload[0] = 0xFF;
        let body_len = 4 + 8 + vp8x_payload.len() + 8 + anim_payload.len();
        let padding_len = total_len.saturating_sub(8 + body_len);
        let padding_chunk_payload = padding_len.saturating_sub(8);
        let riff_size = (body_len
            + if padding_len >= 8 {
                8 + padding_chunk_payload
            } else {
                0
            }) as u32;

        let mut out = Vec::with_capacity(8 + riff_size as usize);
        out.extend_from_slice(b"RIFF");
        out.extend_from_slice(&riff_size.to_le_bytes());
        out.extend_from_slice(b"WEBP");
        out.extend_from_slice(b"VP8X");
        out.extend_from_slice(&(vp8x_payload.len() as u32).to_le_bytes());
        out.extend_from_slice(&vp8x_payload);
        out.extend_from_slice(b"ANIM");
        out.extend_from_slice(&(anim_payload.len() as u32).to_le_bytes());
        out.extend_from_slice(&anim_payload);
        if padding_len >= 8 {
            out.extend_from_slice(b"JUNK");
            out.extend_from_slice(&(padding_chunk_payload as u32).to_le_bytes());
            out.resize(out.len() + padding_chunk_payload, 0);
        }
        out
    }

    fn has_webp_chunk(bytes: &[u8], target: &[u8; 4]) -> bool {
        if bytes.len() < 12 || &bytes[..4] != b"RIFF" || &bytes[8..12] != b"WEBP" {
            return false;
        }
        let mut offset = 12;
        while offset + 8 <= bytes.len() {
            let fourcc = &bytes[offset..offset + 4];
            let size = u32::from_le_bytes([
                bytes[offset + 4],
                bytes[offset + 5],
                bytes[offset + 6],
                bytes[offset + 7],
            ]) as usize;
            if fourcc == target {
                return true;
            }
            offset = offset + 8 + size + (size & 1);
        }
        false
    }

    #[test]
    fn compresses_static_png_and_preserves_alpha_as_webp() {
        let opaque_png = make_png(128, 96, false);
        let (webp, mime) = prepare_cloud_image(opaque_png).unwrap();
        assert_eq!(mime, "image/webp");
        assert_eq!(&webp[..4], b"RIFF");
        assert_eq!(&webp[8..12], b"WEBP");
        let decoded = image::load_from_memory(&webp).unwrap();
        assert_eq!(decoded.dimensions(), (128, 96));

        let alpha_png = make_png(64, 64, true);
        let (alpha_webp, alpha_mime) = prepare_cloud_image(alpha_png).unwrap();
        assert_eq!(alpha_mime, "image/webp");
        let info = zenwebp::ImageInfo::from_webp(&alpha_webp).unwrap();
        assert!(info.has_alpha);
        assert_eq!((info.width, info.height), (64, 64));
    }

    #[test]
    fn applies_exif_orientation_and_strips_exif_metadata() {
        let marker = b"SECRET-GPS-TAG";
        let jpeg = make_jpeg_with_exif(32, 16, 6, marker);
        let (webp, mime) = prepare_cloud_image(jpeg).unwrap();
        assert_eq!(mime, "image/webp");
        assert!(!webp.windows(marker.len()).any(|w| w == marker));
        assert!(!has_webp_chunk(&webp, b"EXIF"));
        assert!(!has_webp_chunk(&webp, b"XMP "));
        let decoded = image::load_from_memory(&webp).unwrap();
        // Orientation 6 (Rotate 90 CW) converts 32x16 to 16x32 before metadata removal.
        assert_eq!(decoded.dimensions(), (16, 32));
    }

    #[test]
    fn downscales_images_exceeding_max_edge_proportionally() {
        let landscape = make_png(3000, 1500, false);
        let (webp, mime) = prepare_cloud_image(landscape).unwrap();
        assert_eq!(mime, "image/webp");
        assert_eq!(
            image::load_from_memory(&webp).unwrap().dimensions(),
            (2048, 1024)
        );

        let portrait = make_png(1600, 3200, false);
        let (webp_p, _) = prepare_cloud_image(portrait).unwrap();
        let (pw, ph) = image::load_from_memory(&webp_p).unwrap().dimensions();
        assert_eq!(ph, 2048);
        assert_eq!(pw, 1024);
    }

    #[test]
    fn protects_long_screenshots_by_short_edge_and_pixel_budget() {
        // 1080x3600: aspect 3.33 > 2.5, short edge 1080 <= 1440, pixels 3.888M <= 4.2M -> keep exact dimensions.
        assert_eq!(cloud_target_bounds(1080, 3600), None);
        let long_fit = make_png(1080, 3600, false);
        let (webp_fit, _) = prepare_cloud_image(long_fit).unwrap();
        assert_eq!(
            image::load_from_memory(&webp_fit).unwrap().dimensions(),
            (1080, 3600)
        );

        // 1080x6000: pixels 6.48M > 4.2M -> scale down by pixel budget while keeping width readable (> 800px).
        let (bw, bh) = cloud_target_bounds(1080, 6000).unwrap();
        assert!((850..=CLOUD_LONG_IMAGE_MAX_SHORT_EDGE_PX).contains(&bw));
        assert!(u64::from(bw) * u64::from(bh) <= CLOUD_LONG_IMAGE_MAX_PIXELS);

        // 2000x6000: short edge 2000 > 1440 and pixels 12M > 4.2M -> satisfies both limits.
        let (bw2, bh2) = cloud_target_bounds(2000, 6000).unwrap();
        assert!(bw2 <= CLOUD_LONG_IMAGE_MAX_SHORT_EDGE_PX);
        assert!(u64::from(bw2) * u64::from(bh2) <= CLOUD_LONG_IMAGE_MAX_PIXELS);
    }

    #[test]
    fn passes_through_animated_gif_and_webp_and_reencodes_single_frame_gif() {
        let anim_gif = make_gif(2);
        let (out_gif, gif_mime) = prepare_cloud_image(anim_gif.clone()).unwrap();
        assert_eq!(gif_mime, "image/gif");
        assert_eq!(out_gif, anim_gif);

        let single_gif = make_gif(1);
        let (out_single, single_mime) = prepare_cloud_image(single_gif).unwrap();
        assert_eq!(single_mime, "image/webp");
        assert_eq!(&out_single[..4], b"RIFF");
        assert_eq!(&out_single[8..12], b"WEBP");

        let anim_webp = make_animated_webp_fixture(64);
        assert!(is_animated_webp(&anim_webp));
        let (out_webp, webp_mime) = prepare_cloud_image(anim_webp.clone()).unwrap();
        assert_eq!(webp_mime, "image/webp");
        assert_eq!(out_webp, anim_webp);

        let oversized_anim_webp = make_animated_webp_fixture(CLOUD_MAX_IMAGE_BYTES + 16);
        assert!(matches!(
            prepare_cloud_image(oversized_anim_webp),
            Err(SessionError::ImageTooLarge { max_bytes })
                if max_bytes == CLOUD_MAX_IMAGE_BYTES as u64
        ));
    }

    #[test]
    fn rejects_oversized_animated_gif_and_disallowed_formats() {
        let mut oversized_gif = make_gif(2);
        oversized_gif.resize(CLOUD_MAX_IMAGE_BYTES + 1, 0);
        assert!(matches!(
            prepare_cloud_image(oversized_gif),
            Err(SessionError::ImageTooLarge { max_bytes })
                if max_bytes == CLOUD_MAX_IMAGE_BYTES as u64
        ));

        let too_large_input = vec![0u8; MAX_IMAGE_BYTES + 1];
        assert!(matches!(
            prepare_cloud_image(too_large_input),
            Err(SessionError::ImageTooLarge { max_bytes })
                if max_bytes == MAX_IMAGE_BYTES as u64
        ));

        for invalid in [
            Vec::new(),
            b"<html>not an image</html>".to_vec(),
            b"<svg xmlns='http://www.w3.org/2000/svg'></svg>".to_vec(),
            b"\x00\x00\x00\x1cftypavif\x00\x00\x00\x00avif".to_vec(),
        ] {
            assert!(matches!(
                prepare_cloud_image(invalid),
                Err(SessionError::ImageUnsupportedFormat)
            ));
        }
    }

    #[test]
    fn validates_cloud_public_url_against_lookalikes_and_injection() {
        let valid = "https://i.146514.xyz/202612/0123456789abcdef0123456789abcdef.webp";
        assert_eq!(
            validate_cloud_public_url(valid, CLOUD_PUBLIC_ORIGIN).unwrap(),
            valid
        );
        for bad in [
            "https://i.146514.xyz.evil.com/202612/a.webp",
            "https://evil-i.146514.xyz/202612/a.webp",
            "https://146514.xyz/202612/a.webp",
            "http://i.146514.xyz/202612/a.webp",
            "https://i.146514.xyz:8443/202612/a.webp",
            "https://user:pass@i.146514.xyz/202612/a.webp",
            "https://i.146514.xyz/202612/a.webp?token=1",
            "https://i.146514.xyz/202612/a.webp#frag",
            "https://i.146514.xyz/../secret.webp",
            "https://i.146514.xyz/202612/%2e%2e/secret.webp",
            "https://i.146514.xyz/202612/a%2fb.webp",
            "https://i.146514.xyz/202612/a.svg",
            "https://i.146514.xyz/",
            "https://i.146514.xyz./202612/a.webp",
        ] {
            assert!(
                validate_cloud_public_url(bad, CLOUD_PUBLIC_ORIGIN).is_err(),
                "expected rejection for {bad}"
            );
        }
    }

    #[test]
    fn uploader_debug_redacts_cdk_and_rejects_non_loopback_http_origin() {
        let uploader = CloudImageUploader {
            cdk: "FLS-ABCD-EFGH-JKLM-NPQR".into(),
        };
        let rendered = format!("{uploader:?}");
        assert!(!rendered.contains("FLS-ABCD"));
        assert!(rendered.contains("redacted"));

        assert!(parse_api_endpoint("http://api.146514.xyz", "/v1/upload").is_err());
        assert!(parse_api_endpoint("http://127.0.0.1:8080", "/v1/upload").is_ok());
    }

    async fn spawn_stub_server(
        status_line: &'static str,
        extra_headers: &'static str,
        body: String,
    ) -> (String, tokio::task::JoinHandle<String>) {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let handle = tokio::spawn(async move {
            let (mut socket, _) = listener.accept().await.unwrap();
            let mut buf = Vec::new();
            let mut tmp = [0u8; 4096];
            let header_end = loop {
                let read = socket.read(&mut tmp).await.unwrap();
                if read == 0 {
                    break buf.len();
                }
                buf.extend_from_slice(&tmp[..read]);
                if let Some(pos) = buf.windows(4).position(|w| w == b"\r\n\r\n") {
                    break pos + 4;
                }
            };
            let head_str = String::from_utf8_lossy(&buf[..header_end]).into_owned();
            let content_len = head_str
                .lines()
                .find_map(|line| {
                    let (k, v) = line.split_once(':')?;
                    if k.eq_ignore_ascii_case("content-length") {
                        v.trim().parse::<usize>().ok()
                    } else {
                        None
                    }
                })
                .unwrap_or(0);
            while buf.len() < header_end + content_len {
                let read = socket.read(&mut tmp).await.unwrap();
                if read == 0 {
                    break;
                }
                buf.extend_from_slice(&tmp[..read]);
            }
            let response = format!(
                "HTTP/1.1 {status_line}\r\nContent-Type: application/json\r\nContent-Length: {}\r\n{extra_headers}Connection: close\r\n\r\n{body}",
                body.len()
            );
            socket.write_all(response.as_bytes()).await.unwrap();
            let _ = socket.shutdown().await;
            head_str
        });
        (format!("http://{addr}"), handle)
    }

    #[tokio::test]
    async fn loopback_upload_and_quota_success_and_url_validation() {
        let png = make_png(32, 32, false);
        let public_origin = "https://i.146514.xyz";
        let expected_url = "https://i.146514.xyz/202612/0123456789abcdef0123456789abcdef.webp";
        let (origin, server) = spawn_stub_server(
            "201 Created",
            "",
            format!(
                r#"{{"url":"{expected_url}","quota":{{"used_bytes":1800000000,"monthly_quota_bytes":2147483648,"period_resets_at":1900000000,"daily_ip_used":2,"daily_ip_limit":5,"daily_ip_resets_at":1899999999}}}}"#
            ),
        )
        .await;
        let result = upload_cloud_image_result_at(
            &origin,
            public_origin,
            "FLS-2222-3333-4444-5555",
            png.clone(),
            None,
        )
        .await
        .unwrap();
        assert_eq!(result.url, expected_url);
        let snapshot = result.quota.unwrap();
        assert_eq!(snapshot.used_bytes, 1_800_000_000);
        assert_eq!(snapshot.monthly_quota_bytes, 2_147_483_648);
        assert_eq!(snapshot.period_resets_at, 1_900_000_000);
        assert_eq!(snapshot.daily_ip_used, 2);
        assert_eq!(snapshot.daily_ip_limit, 5);
        assert_eq!(snapshot.daily_ip_resets_at, 1_899_999_999);
        let req_head = server.await.unwrap();
        assert!(req_head.starts_with("PUT /v1/upload HTTP/1.1"));
        assert!(
            req_head
                .to_ascii_lowercase()
                .contains("authorization: bearer fls-2222-3333-4444-5555")
        );
        assert!(
            req_head
                .to_ascii_lowercase()
                .contains("content-type: image/webp")
        );

        let (bad_origin, bad_server) = spawn_stub_server(
            "201 Created",
            "",
            r#"{"url":"https://i.146514.xyz.evil.com/202612/a.webp"}"#.into(),
        )
        .await;
        assert!(
            upload_cloud_image_result_at(
                &bad_origin,
                public_origin,
                "FLS-2222-3333-4444-5555",
                png,
                None
            )
            .await
            .is_err()
        );
        let _ = bad_server.await.unwrap();

        let (quota_origin, quota_server) = spawn_stub_server(
            "200 OK",
            "",
            r#"{"status":"active","expires_at":2000000000,"period_resets_at":1900000000,"monthly_quota_bytes":2147483648,"used_bytes":1024,"max_single_bytes":5242880,"daily_ip_used":3,"daily_ip_limit":5,"daily_ip_resets_at":1899999999}"#.into(),
        )
        .await;
        let quota = check_cloud_image_quota_at(&quota_origin, "FLS-2222-3333-4444-5555")
            .await
            .unwrap();
        assert_eq!(quota.status, "active");
        assert_eq!(quota.used_bytes, 1024);
        assert_eq!(quota.max_single_bytes, 5_242_880);
        assert_eq!(quota.daily_ip_used, 3);
        assert_eq!(quota.daily_ip_limit, 5);
        assert_eq!(quota.daily_ip_resets_at, 1_899_999_999);
        let quota_head = quota_server.await.unwrap();
        assert!(quota_head.starts_with("GET /v1/quota HTTP/1.1"));
    }

    #[tokio::test]
    async fn loopback_rejects_redirects_and_maps_all_error_codes() {
        let png = make_png(16, 16, false);
        for status_line in ["301 Moved Permanently", "302 Found"] {
            let (origin, server) = spawn_stub_server(
                status_line,
                "Location: https://evil.example.com/capture\r\n",
                String::new(),
            )
            .await;
            let err = upload_cloud_image_result_at(
                &origin,
                CLOUD_PUBLIC_ORIGIN,
                "FLS-2222-3333-4444-5555",
                png.clone(),
                None,
            )
            .await
            .unwrap_err();
            assert!(
                matches!(&err, SessionError::Transfer(msg) if msg == "cloud image host returned a redirect"),
                "unexpected error for {status_line}: {err:?}"
            );
            let _ = server.await.unwrap();

            let (q_origin, q_server) = spawn_stub_server(
                status_line,
                "Location: https://evil.example.com/capture\r\n",
                String::new(),
            )
            .await;
            let q_err = check_cloud_image_quota_at(&q_origin, "FLS-2222-3333-4444-5555")
                .await
                .unwrap_err();
            assert!(matches!(
                &q_err,
                SessionError::Transfer(msg) if msg == "cloud image host returned a redirect"
            ));
            let _ = q_server.await.unwrap();
        }

        let cases = [
            ("401 Unauthorized", r#"{"code":"CDK_INVALID"}"#, "invalid"),
            (
                "402 Payment Required",
                r#"{"code":"CDK_EXPIRED"}"#,
                "expired",
            ),
            ("403 Forbidden", r#"{"code":"CDK_BLOCKED"}"#, "blocked"),
            (
                "403 Forbidden",
                r#"{"code":"CONTENT_BLOCKED"}"#,
                "content_blocked",
            ),
            (
                "413 Payload Too Large",
                r#"{"code":"IMAGE_TOO_LARGE","max_bytes":5242880}"#,
                "too_large",
            ),
            (
                "415 Unsupported Media Type",
                r#"{"code":"UNSUPPORTED_FORMAT"}"#,
                "unsupported",
            ),
            (
                "429 Too Many Requests",
                r#"{"code":"QUOTA_EXCEEDED","period_resets_at":1900000000}"#,
                "quota_with_reset",
            ),
            (
                "429 Too Many Requests",
                r#"{"code":"DAILY_IP_LIMIT","daily_ip_resets_at":1899999999}"#,
                "daily_ip",
            ),
            ("401 Unauthorized", "", "invalid"),
            ("402 Payment Required", "", "expired"),
            ("403 Forbidden", "", "blocked"),
            ("413 Payload Too Large", "", "too_large"),
            ("415 Unsupported Media Type", "", "unsupported"),
            ("429 Too Many Requests", "", "quota_no_reset"),
        ];
        for (status_line, body, expected) in cases {
            let (origin, server) = spawn_stub_server(status_line, "", body.into()).await;
            let err = upload_cloud_image_result_at(
                &origin,
                CLOUD_PUBLIC_ORIGIN,
                "FLS-2222-3333-4444-5555",
                png.clone(),
                None,
            )
            .await
            .unwrap_err();
            match expected {
                "invalid" => assert!(matches!(err, SessionError::CloudCdkInvalid)),
                "expired" => assert!(matches!(err, SessionError::CloudCdkExpired)),
                "blocked" => assert!(matches!(err, SessionError::CloudCdkBlocked)),
                "content_blocked" => assert!(matches!(err, SessionError::CloudContentBlocked)),
                "too_large" => assert!(matches!(
                    err,
                    SessionError::ImageTooLarge {
                        max_bytes: 5_242_880
                    }
                )),
                "unsupported" => assert!(matches!(err, SessionError::ImageUnsupportedFormat)),
                "quota_with_reset" => assert!(matches!(
                    err,
                    SessionError::CloudQuotaExceeded {
                        resets_at: Some(1_900_000_000)
                    }
                )),
                "daily_ip" => assert!(matches!(
                    err,
                    SessionError::CloudDailyIpLimit {
                        resets_at: Some(1_899_999_999)
                    }
                )),
                "quota_no_reset" => assert!(matches!(
                    err,
                    SessionError::CloudQuotaExceeded { resets_at: None }
                )),
                _ => panic!("unknown expected variant"),
            }
            let _ = server.await.unwrap();
        }
    }

    #[test]
    fn generates_thumbnail_for_large_static_images_and_skips_small_or_animated() {
        let large_png = make_png(1280, 960, false);
        let prepared = prepare_cloud_image_with_thumb(large_png).unwrap();
        assert_eq!(prepared.mime, "image/webp");
        let thumb = prepared
            .thumb_bytes
            .as_ref()
            .expect("large static image should generate thumbnail");
        assert!(thumb.len() <= CLOUD_MAX_THUMB_BYTES);
        assert!(thumb.len() < prepared.bytes.len());
        let decoded_thumb = image::load_from_memory(thumb).unwrap();
        assert_eq!(decoded_thumb.dimensions(), (640, 480));

        // Edge exactly 640px should skip thumbnail.
        let small_png = make_png(640, 480, false);
        let small_prepared = prepare_cloud_image_with_thumb(small_png).unwrap();
        assert!(small_prepared.thumb_bytes.is_none());

        // Animated GIF and WebP skip thumbnail.
        let anim_gif = make_gif(2);
        assert!(
            prepare_cloud_image_with_thumb(anim_gif)
                .unwrap()
                .thumb_bytes
                .is_none()
        );
        let anim_webp = make_animated_webp_fixture(64);
        assert!(
            prepare_cloud_image_with_thumb(anim_webp)
                .unwrap()
                .thumb_bytes
                .is_none()
        );

        // Guard rails: reject empty, > 256 KiB, or >= main size thumbnails.
        assert!(select_usable_thumb(Vec::new(), 1024).is_none());
        assert!(select_usable_thumb(vec![1u8; CLOUD_MAX_THUMB_BYTES + 1], 1_000_000).is_none());
        assert!(select_usable_thumb(vec![1u8; 500], 500).is_none());
        assert!(select_usable_thumb(vec![1u8; 501], 500).is_none());
        assert!(select_usable_thumb(vec![1u8; 499], 500).is_some());
    }

    #[test]
    fn derives_cloud_thumbnail_url_only_for_valid_paired_cloud_urls() {
        let paired = "https://i.146514.xyz/202612/p_0123456789abcdef0123456789abcdef.webp";
        assert_eq!(
            derive_cloud_thumbnail_url(paired, CLOUD_PUBLIC_ORIGIN).as_deref(),
            Some("https://i.146514.xyz/202612/t_0123456789abcdef0123456789abcdef.webp")
        );
        let paired_png = "https://i.146514.xyz/202612/p_0123456789ABCDEF0123456789ABCDEF.PNG";
        assert_eq!(
            derive_cloud_thumbnail_url(paired_png, CLOUD_PUBLIC_ORIGIN).as_deref(),
            Some("https://i.146514.xyz/202612/t_0123456789abcdef0123456789abcdef.webp")
        );
        let paired_upper_webp =
            "https://i.146514.xyz/202612/p_0123456789abcdef0123456789abcdef.WEBP";
        assert_eq!(
            derive_cloud_thumbnail_url(paired_upper_webp, CLOUD_PUBLIC_ORIGIN).as_deref(),
            Some("https://i.146514.xyz/202612/t_0123456789abcdef0123456789abcdef.webp")
        );
        for non_paired in [
            "https://i.146514.xyz/202612/0123456789abcdef0123456789abcdef.webp",
            "https://i.146514.xyz/202612/t_0123456789abcdef0123456789abcdef.webp",
            "https://i.146514.xyz/202612/P_0123456789abcdef0123456789abcdef.webp",
            "https://i.146514.xyz/202612/p_0123456789abcdef0123456789abcdef.foo.webp",
            "https://i.146514.xyz/202612/p_short.webp",
            "https://i.146514.xyz/badym/p_0123456789abcdef0123456789abcdef.webp",
            "https://i.146514.xyz/202612/extra/p_0123456789abcdef0123456789abcdef.webp",
            "https://evil.example.com/202612/p_0123456789abcdef0123456789abcdef.webp",
            "https://i.146514.xyz/202612/p_0123456789abcdef0123456789abcdef.webp?q=1",
        ] {
            assert!(
                derive_cloud_thumbnail_url(non_paired, CLOUD_PUBLIC_ORIGIN).is_none(),
                "expected None for {non_paired}"
            );
        }
    }

    #[tokio::test]
    async fn loopback_posts_multipart_for_large_image_and_seeds_paired_disk_cache() {
        let large_png = make_png(1280, 960, false);
        let prepared = prepare_cloud_image_with_thumb(large_png.clone()).unwrap();
        let expected_thumb = prepared.thumb_bytes.clone().unwrap();

        let expected_url = "https://i.146514.xyz/202612/p_0123456789abcdef0123456789abcdef.webp";
        let expected_thumb_url =
            "https://i.146514.xyz/202612/t_0123456789abcdef0123456789abcdef.webp";

        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let server = tokio::spawn(async move {
            let (mut socket, _) = listener.accept().await.unwrap();
            let mut buf = Vec::new();
            let mut tmp = [0u8; 4096];
            let header_end = loop {
                let read = socket.read(&mut tmp).await.unwrap();
                if read == 0 {
                    break buf.len();
                }
                buf.extend_from_slice(&tmp[..read]);
                if let Some(pos) = buf.windows(4).position(|w| w == b"\r\n\r\n") {
                    break pos + 4;
                }
            };
            let head_str = String::from_utf8_lossy(&buf[..header_end]).into_owned();
            let content_len = head_str
                .lines()
                .find_map(|line| {
                    let (k, v) = line.split_once(':')?;
                    if k.eq_ignore_ascii_case("content-length") {
                        v.trim().parse::<usize>().ok()
                    } else {
                        None
                    }
                })
                .unwrap_or(0);
            while buf.len() < header_end + content_len {
                let read = socket.read(&mut tmp).await.unwrap();
                if read == 0 {
                    break;
                }
                buf.extend_from_slice(&tmp[..read]);
            }
            let body = format!(r#"{{"url":"{expected_url}"}}"#);
            let response = format!(
                "HTTP/1.1 201 Created\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                body.len()
            );
            socket.write_all(response.as_bytes()).await.unwrap();
            let _ = socket.shutdown().await;
            (head_str, buf[header_end..].to_vec())
        });

        let result = upload_cloud_image_result_at(
            &format!("http://{addr}"),
            CLOUD_PUBLIC_ORIGIN,
            "FLS-2222-3333-4444-5555",
            large_png,
            None,
        )
        .await
        .unwrap();
        assert_eq!(result.url, expected_url);

        let (req_head, req_body) = server.await.unwrap();
        assert!(req_head.starts_with("POST /v1/upload HTTP/1.1"));
        assert!(
            req_head
                .to_ascii_lowercase()
                .contains("content-type: multipart/form-data; boundary=")
        );
        let body_lossy = String::from_utf8_lossy(&req_body);
        assert!(body_lossy.contains("name=\"image\""));
        assert!(body_lossy.contains("name=\"thumb\""));

        // Verify paired cache seeding writes both p_ main image and t_ thumbnail.
        let cache_dir = std::env::temp_dir().join(format!(
            "flspeak-cloud-thumb-cache-{}",
            rand::random::<u64>()
        ));
        std::fs::create_dir_all(&cache_dir).unwrap();
        seed_cloud_upload_cache_with(
            |url, bytes| {
                super::super::images::seed_remote_image_cache_in(cache_dir.clone(), url, bytes)
            },
            expected_url,
            CLOUD_PUBLIC_ORIGIN,
            prepared.bytes.clone(),
            Some(expected_thumb.clone()),
        );
        let cached_main =
            super::super::images::load_remote_image_cache_in(cache_dir.clone(), expected_url)
                .await
                .expect("main p_ image must be seeded in disk cache");
        let cached_thumb =
            super::super::images::load_remote_image_cache_in(cache_dir.clone(), expected_thumb_url)
                .await
                .expect("paired t_ thumbnail must be seeded in disk cache");
        assert_eq!(cached_main, prepared.bytes);
        assert_eq!(cached_thumb, expected_thumb);
        let _ = std::fs::remove_dir_all(&cache_dir);
    }
}
