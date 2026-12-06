import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

// Распаковка zip без внешних программ и пакетов. В Windows 7 нет tar.exe (он появился в Windows 10),
// а Expand-Archive нет в PowerShell 2.0. Поддерживаются способы сжатия «без сжатия» и deflate
// (так устроены все нужные нам архивы). Zip64 не нужен: файлы небольшие.

class ZipEntry {
  final String name;
  final int method, csize, usize, offset, flags;
  ZipEntry(this.name, this.method, this.csize, this.usize, this.offset, this.flags);
}

class ZipException implements Exception {
  final String message;
  ZipException(this.message);
  @override
  String toString() => message;
}

/// Каталог архива (central directory).
List<ZipEntry> zipEntries(Uint8List buf) {
  final bd = ByteData.sublistView(buf);
  var eocd = -1;
  final stop = buf.length - 22 - 65535 < 0 ? 0 : buf.length - 22 - 65535;
  for (var i = buf.length - 22; i >= stop; i--) {
    if (bd.getUint32(i, Endian.little) == 0x06054b50) {
      eocd = i;
      break;
    }
  }
  if (eocd < 0) throw ZipException('Это не zip-архив');
  final count = bd.getUint16(eocd + 10, Endian.little);
  var p = bd.getUint32(eocd + 16, Endian.little);
  final out = <ZipEntry>[];
  for (var n = 0; n < count; n++) {
    if (p + 46 > buf.length || bd.getUint32(p, Endian.little) != 0x02014b50) throw ZipException('Повреждён каталог архива');
    final flags = bd.getUint16(p + 8, Endian.little), method = bd.getUint16(p + 10, Endian.little);
    final csize = bd.getUint32(p + 20, Endian.little), usize = bd.getUint32(p + 24, Endian.little);
    final nlen = bd.getUint16(p + 28, Endian.little), elen = bd.getUint16(p + 30, Endian.little), clen = bd.getUint16(p + 32, Endian.little);
    final off = bd.getUint32(p + 42, Endian.little);
    final raw = buf.sublist(p + 46, p + 46 + nlen);
    final name = (flags & 0x800) != 0 ? utf8.decode(raw, allowMalformed: true) : latin1.decode(raw);
    out.add(ZipEntry(name, method, csize, usize, off, flags));
    p += 46 + nlen + elen + clen;
  }
  return out;
}

/// Содержимое одного файла из архива.
Uint8List zipRead(Uint8List buf, ZipEntry e) {
  if ((e.flags & 1) != 0) throw ZipException('Архив зашифрован');
  final bd = ByteData.sublistView(buf);
  if (e.offset + 30 > buf.length || bd.getUint32(e.offset, Endian.little) != 0x04034b50) throw ZipException('Повреждён заголовок файла в архиве');
  final start = e.offset + 30 + bd.getUint16(e.offset + 26, Endian.little) + bd.getUint16(e.offset + 28, Endian.little);
  if (start + e.csize > buf.length) throw ZipException('Архив обрезан');
  final raw = Uint8List.sublistView(buf, start, start + e.csize);
  if (e.method == 0) return Uint8List.fromList(raw);
  if (e.method == 8) return Uint8List.fromList(ZLibCodec(raw: true).decode(raw));
  throw ZipException('Способ сжатия ${e.method} не поддерживается');
}

String _baseName(String n) => n.substring(n.lastIndexOf('/') + 1);

/// Распаковывает zip в папку [dest]. [files] — необязательный список имён (путь внутри архива или просто имя файла):
/// тогда извлекаются только они, без вложенных папок. Без списка — всё, с сохранением структуры папок.
void unzip(String zipPath, String dest, [List<String>? files]) {
  final buf = File(zipPath).readAsBytesSync();
  final root = Directory(dest).absolute.path;
  final sep = Platform.pathSeparator;
  final want = (files != null && files.isNotEmpty) ? files.map((f) => f.toLowerCase()).toSet() : null;
  final done = <String>{};
  for (final e in zipEntries(buf)) {
    if (e.name.endsWith('/')) continue;
    final norm = e.name.replaceAll('\\', '/');
    final base = _baseName(norm);
    if (want != null && !want.contains(norm.toLowerCase()) && !want.contains(base.toLowerCase())) continue;
    final rel = want != null ? base : norm;
    final parts = rel.split('/').where((s) => s.isNotEmpty).toList();
    // защита от ../, абсолютных путей и имён дисков
    if (parts.isEmpty || rel.startsWith('/') || parts.any((s) => s == '..' || s == '.' || s.contains(':'))) {
      throw ZipException('Недопустимый путь в архиве: ${e.name}');
    }
    final target = File('$root$sep${parts.join(sep)}');
    target.parent.createSync(recursive: true);
    target.writeAsBytesSync(zipRead(buf, e));
    done.add(base.toLowerCase());
  }
  if (want != null) {
    for (final f in want) {
      if (!done.contains(_baseName(f))) throw ZipException('В архиве нет файла $f');
    }
  }
}