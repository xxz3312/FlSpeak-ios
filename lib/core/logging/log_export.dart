import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'json_lines_file_observer.dart';
import 'logger.dart';

enum LogExportStatus { exported, cancelled, empty }

typedef LogExporter = Future<LogExportStatus> Function(
  Directory logDir,
  Future<bool> Function(String path, String name) exportFile,
);

final logExportProvider = Provider<LogExporter>(
  (ref) =>
      (logDir, exportFile) =>
          exportLogArchive(logDir: logDir, exportFile: exportFile),
);

/// 生成跨平台安全的日志压缩包文件名（UTC 时间戳，不含冒号）。
String suggestedLogArchiveName(DateTime now) {
  final utc = now.toUtc();
  String two(int value) => value.toString().padLeft(2, '0');
  final date =
      '${utc.year.toString().padLeft(4, '0')}${two(utc.month)}${two(utc.day)}';
  final time = '${two(utc.hour)}${two(utc.minute)}${two(utc.second)}';
  return 'flspeak-logs-$date-$time.zip';
}

/// 将日志目录内的滚动日志文件打包为临时 `.zip` 并经由 [exportFile] 导出。
Future<LogExportStatus> exportLogArchive({
  required Directory logDir,
  required Future<bool> Function(String path, String name) exportFile,
  Future<void> Function()? flushLogs,
  Future<Directory> Function()? tempRootProvider,
  DateTime Function()? now,
  Future<int> Function(String outputPath, List<String> sourcePaths)?
  writeArchive,
}) async {
  Directory? tempDir;
  try {
    final String archivePath;
    final String archiveName;
    try {
      await (flushLogs ?? flushFrontendLogs)();
      if (!await logDir.exists()) {
        return LogExportStatus.empty;
      }

      final logPaths = <String>[];
      await for (final entity in logDir.list(followLinks: false)) {
        if (entity is! File) continue;
        if (!JsonLinesFileObserver.logNamePattern.hasMatch(
          p.basename(entity.path),
        )) {
          continue;
        }
        logPaths.add(entity.path);
      }
      logPaths.sort((a, b) => p.basename(a).compareTo(p.basename(b)));
      if (logPaths.isEmpty) {
        return LogExportStatus.empty;
      }

      final suggestedName = suggestedLogArchiveName((now ?? DateTime.now)());
      final root = await (tempRootProvider ?? getTemporaryDirectory)();
      tempDir = await Directory(root.path).createTemp('flspeak-logs-');
      final outputPath = p.join(tempDir.path, suggestedName);
      final entryCount = await (writeArchive ?? _writeZipArchiveInIsolate)(
        outputPath,
        logPaths,
      );
      if (entryCount == 0) {
        return LogExportStatus.empty;
      }
      archivePath = outputPath;
      archiveName = suggestedName;
    } on Object catch (error, stackTrace) {
      logWarn(
        'failed to prepare log archive',
        target: 'app',
        fields: <String, dynamic>{
          'operation': 'exportLogs',
          'error_type': error.runtimeType.toString(),
        },
        error: error,
        stackTrace: stackTrace,
      );
      rethrow;
    }

    final saved = await exportFile(archivePath, archiveName);
    return saved ? LogExportStatus.exported : LogExportStatus.cancelled;
  } finally {
    if (tempDir != null) {
      await _deleteTempDir(tempDir);
    }
  }
}

Future<void> _deleteTempDir(Directory tempDir) async {
  try {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  } on FileSystemException {
    // Best-effort temp cleanup.
  }
}

const int _zipUtf8Flag = 0x0800;
const int _zipVersion = 20;
const int _zipMethodStore = 0;
const int _zipMethodDeflate = 8;
const int _zipMaxUint16 = 0xFFFF;
const int _zipMaxUint32 = 0xFFFFFFFF;
final _rawDeflateCodec = ZLibCodec(raw: true);

final Uint32List _crc32Table = _buildCrc32Table();

Uint32List _buildCrc32Table() {
  final table = Uint32List(256);
  for (var i = 0; i < 256; i++) {
    var crc = i;
    for (var bit = 0; bit < 8; bit++) {
      if ((crc & 1) != 0) {
        crc = (crc >>> 1) ^ 0xEDB88320;
      } else {
        crc = crc >>> 1;
      }
    }
    table[i] = crc;
  }
  return table;
}

int _crc32(Uint8List bytes) {
  var crc = 0xFFFFFFFF;
  for (final byte in bytes) {
    crc = _crc32Table[(crc ^ byte) & 0xFF] ^ (crc >>> 8);
  }
  return (crc ^ 0xFFFFFFFF) & 0xFFFFFFFF;
}

(int time, int date) _dosDateTime(DateTime utc) {
  final year = utc.year.clamp(1980, 2107);
  final dosTime = (utc.hour << 11) | (utc.minute << 5) | (utc.second >> 1);
  final dosDate = ((year - 1980) << 9) | (utc.month << 5) | utc.day;
  return (dosTime, dosDate);
}

class _CentralDirRecord {
  const _CentralDirRecord({
    required this.nameBytes,
    required this.method,
    required this.dosTime,
    required this.dosDate,
    required this.crc32,
    required this.compressedSize,
    required this.uncompressedSize,
    required this.localHeaderOffset,
  });

  final Uint8List nameBytes;
  final int method;
  final int dosTime;
  final int dosDate;
  final int crc32;
  final int compressedSize;
  final int uncompressedSize;
  final int localHeaderOffset;
}

Future<int> _writeZipArchiveInIsolate(
  String outputPath,
  List<String> sourcePaths,
) => Isolate.run(() => _writeZipArchive(outputPath, sourcePaths));

Future<int> _writeZipArchive(
  String outputPath,
  List<String> sourcePaths,
) async {
  final handle = await File(outputPath).open(mode: FileMode.write);
  final centralEntries = <_CentralDirRecord>[];
  var offset = 0;

  try {
    for (final sourcePath in sourcePaths) {
      final file = File(sourcePath);
      final Uint8List rawBytes;
      final DateTime modifiedUtc;
      try {
        rawBytes = await file.readAsBytes();
        modifiedUtc = (await file.lastModified()).toUtc();
      } on PathNotFoundException {
        continue;
      }

      if (centralEntries.length >= _zipMaxUint16 - 1) {
        throw const FormatException('Too many log files for ZIP32 archive');
      }
      final nameBytes = Uint8List.fromList(utf8.encode(p.basename(sourcePath)));
      if (nameBytes.length > _zipMaxUint16) {
        throw const FormatException('Log file name exceeds ZIP32 limit');
      }

      final crc = _crc32(rawBytes);
      final (dosTime, dosDate) = _dosDateTime(modifiedUtc);
      var method = _zipMethodStore;
      var payload = rawBytes;
      if (rawBytes.isNotEmpty) {
        final encoded = _rawDeflateCodec.encode(rawBytes);
        final deflated = encoded is Uint8List
            ? encoded
            : Uint8List.fromList(encoded);
        if (deflated.length < rawBytes.length) {
          method = _zipMethodDeflate;
          payload = deflated;
        }
      }

      if (rawBytes.length >= _zipMaxUint32 ||
          payload.length >= _zipMaxUint32 ||
          offset >= _zipMaxUint32) {
        throw const FormatException('Log archive exceeds ZIP32 size limit');
      }

      final entry = _CentralDirRecord(
        nameBytes: nameBytes,
        method: method,
        dosTime: dosTime,
        dosDate: dosDate,
        crc32: crc,
        compressedSize: payload.length,
        uncompressedSize: rawBytes.length,
        localHeaderOffset: offset,
      );
      final localHeader = _buildLocalFileHeader(entry);
      await handle.writeFrom(localHeader);
      await handle.writeFrom(nameBytes);
      if (payload.isNotEmpty) {
        await handle.writeFrom(payload);
      }

      centralEntries.add(entry);
      offset += localHeader.length + nameBytes.length + payload.length;
    }

    if (centralEntries.isEmpty) {
      return 0;
    }

    final centralDirOffset = offset;
    var centralDirSize = 0;
    for (final entry in centralEntries) {
      final header = _buildCentralDirHeader(entry);
      await handle.writeFrom(header);
      await handle.writeFrom(entry.nameBytes);
      centralDirSize += header.length + entry.nameBytes.length;
    }

    if (centralDirOffset >= _zipMaxUint32 || centralDirSize >= _zipMaxUint32) {
      throw const FormatException(
        'Log archive central directory exceeds ZIP32 limit',
      );
    }

    final eocd = _buildEndOfCentralDir(
      entryCount: centralEntries.length,
      centralDirSize: centralDirSize,
      centralDirOffset: centralDirOffset,
    );
    await handle.writeFrom(eocd);
    await handle.flush();
    return centralEntries.length;
  } finally {
    await handle.close();
  }
}

Uint8List _buildLocalFileHeader(_CentralDirRecord entry) {
  final data = ByteData(30);
  data.setUint32(0, 0x04034b50, Endian.little);
  data.setUint16(4, _zipVersion, Endian.little);
  data.setUint16(6, _zipUtf8Flag, Endian.little);
  data.setUint16(8, entry.method, Endian.little);
  data.setUint16(10, entry.dosTime, Endian.little);
  data.setUint16(12, entry.dosDate, Endian.little);
  data.setUint32(14, entry.crc32, Endian.little);
  data.setUint32(18, entry.compressedSize, Endian.little);
  data.setUint32(22, entry.uncompressedSize, Endian.little);
  data.setUint16(26, entry.nameBytes.length, Endian.little);
  data.setUint16(28, 0, Endian.little);
  return data.buffer.asUint8List();
}

Uint8List _buildCentralDirHeader(_CentralDirRecord entry) {
  final data = ByteData(46);
  data.setUint32(0, 0x02014b50, Endian.little);
  data.setUint16(4, _zipVersion, Endian.little);
  data.setUint16(6, _zipVersion, Endian.little);
  data.setUint16(8, _zipUtf8Flag, Endian.little);
  data.setUint16(10, entry.method, Endian.little);
  data.setUint16(12, entry.dosTime, Endian.little);
  data.setUint16(14, entry.dosDate, Endian.little);
  data.setUint32(16, entry.crc32, Endian.little);
  data.setUint32(20, entry.compressedSize, Endian.little);
  data.setUint32(24, entry.uncompressedSize, Endian.little);
  data.setUint16(28, entry.nameBytes.length, Endian.little);
  data.setUint16(30, 0, Endian.little);
  data.setUint16(32, 0, Endian.little);
  data.setUint16(34, 0, Endian.little);
  data.setUint16(36, 0, Endian.little);
  data.setUint32(38, 0, Endian.little);
  data.setUint32(42, entry.localHeaderOffset, Endian.little);
  return data.buffer.asUint8List();
}

Uint8List _buildEndOfCentralDir({
  required int entryCount,
  required int centralDirSize,
  required int centralDirOffset,
}) {
  final data = ByteData(22);
  data.setUint32(0, 0x06054b50, Endian.little);
  data.setUint16(4, 0, Endian.little);
  data.setUint16(6, 0, Endian.little);
  data.setUint16(8, entryCount, Endian.little);
  data.setUint16(10, entryCount, Endian.little);
  data.setUint32(12, centralDirSize, Endian.little);
  data.setUint32(16, centralDirOffset, Endian.little);
  data.setUint16(20, 0, Endian.little);
  return data.buffer.asUint8List();
}
