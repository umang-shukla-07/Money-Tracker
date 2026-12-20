import 'dart:convert';
import 'dart:typed_data';
import 'package:crypto/crypto.dart' as crypto;
import 'package:pointycastle/export.dart';
import 'package:xml/xml.dart';

class StatementPasswordRequiredException implements Exception {
  final String message;
  const StatementPasswordRequiredException(this.message);
  @override
  String toString() => message;
}

class StatementWrongPasswordException implements Exception {
  final String message;
  const StatementWrongPasswordException(this.message);
  @override
  String toString() => message;
}

/// Decrypts Microsoft OOXML (CDFV2 / Agile Encryption) password-protected `.xlsx` files
/// cleanly in pure Dart without leaving the user's device.
class OoxmlDecryptor {
  static const List<int> _cdfMagic = [
    0xD0,
    0xCF,
    0x11,
    0xE0,
    0xA1,
    0xB1,
    0x1A,
    0xE1,
  ];

  static bool isCdfv2Encrypted(Uint8List bytes) {
    if (bytes.length < 512) return false;
    for (int i = 0; i < _cdfMagic.length; i++) {
      if (bytes[i] != _cdfMagic[i]) return false;
    }
    return true;
  }

  /// Decrypts an OOXML Agile-encrypted `.xlsx` payload using [password].
  /// Throws [StatementPasswordRequiredException] if [password] is empty, or
  /// [StatementWrongPasswordException] if the password does not match.
  static Uint8List decryptXlsx(Uint8List cdfBytes, String? password) {
    if (password == null || password.isEmpty) {
      throw const StatementPasswordRequiredException(
        'This Excel statement is password-protected. Please enter its password.',
      );
    }

    final ole = _OleReader(cdfBytes);
    final encInfo = ole.readStream('EncryptionInfo');
    final encPkg = ole.readStream('EncryptedPackage');
    if (encInfo == null || encPkg == null || encInfo.length < 8) {
      throw const FormatException(
        'Unsupported legacy .xls or unrecognized encrypted spreadsheet format. Please export as .xlsx, .csv, or .pdf.',
      );
    }

    final infoView = ByteData.sublistView(encInfo);
    final vMajor = infoView.getUint16(0, Endian.little);
    final vMinor = infoView.getUint16(2, Endian.little);
    if (vMajor != 4 || vMinor != 4) {
      throw const FormatException(
        'Only OOXML Agile Encryption (.xlsx) is supported directly. Please export as PDF or CSV.',
      );
    }

    final xmlStr = utf8.decode(encInfo.sublist(8), allowMalformed: true).trim();
    final doc = XmlDocument.parse(xmlStr);

    final keyDataEl = doc.findAllElements('keyData').first;
    final keyDataSalt = base64.decode(keyDataEl.getAttribute('saltValue')!);
    final keyDataHash = keyDataEl.getAttribute('hashAlgorithm') ?? 'SHA512';
    final blockSize = int.parse(keyDataEl.getAttribute('blockSize') ?? '16');

    final pwKeyEl = doc.descendants
        .whereType<XmlElement>()
        .firstWhere((e) => e.name.local == 'encryptedKey');

    final spinCount = int.parse(pwKeyEl.getAttribute('spinCount') ?? '100000');
    final pwSalt = base64.decode(pwKeyEl.getAttribute('saltValue')!);
    final pwHashAlg = pwKeyEl.getAttribute('hashAlgorithm') ?? 'SHA512';
    final pwKeyBits = int.parse(pwKeyEl.getAttribute('keyBits') ?? '256');
    final encVerifierInput =
        base64.decode(pwKeyEl.getAttribute('encryptedVerifierHashInput')!);
    final encVerifierValue =
        base64.decode(pwKeyEl.getAttribute('encryptedVerifierHashValue')!);
    final encKeyValue =
        base64.decode(pwKeyEl.getAttribute('encryptedKeyValue')!);

    const blockVerifierInput = [0xfe, 0xa7, 0xd2, 0x76, 0x3b, 0x4b, 0x9e, 0x79];
    const blockVerifierValue = [0xd7, 0xaa, 0x0f, 0x6d, 0x30, 0x61, 0x34, 0x4e];
    const blockKeyValue = [0x14, 0x6e, 0x0b, 0xe7, 0xab, 0xac, 0xd0, 0xd6];

    final hBase = _agileInitialHash(password, pwSalt, pwHashAlg, spinCount);
    final pwIv = _fitLength(pwSalt, 16);

    final kVerifyIn =
        _agileDeriveKey(hBase, blockVerifierInput, pwHashAlg, pwKeyBits ~/ 8);
    final kVerifyVal =
        _agileDeriveKey(hBase, blockVerifierValue, pwHashAlg, pwKeyBits ~/ 8);
    final decVerifyIn = _aesCbcDecrypt(kVerifyIn, pwIv, encVerifierInput);
    final decVerifyVal = _aesCbcDecrypt(kVerifyVal, pwIv, encVerifierValue);

    final expectedHash = _hashBytes(pwHashAlg, decVerifyIn);
    final cmpLen = expectedHash.length <= decVerifyVal.length
        ? expectedHash.length
        : decVerifyVal.length;
    bool ok = true;
    for (int i = 0; i < cmpLen; i++) {
      if (expectedHash[i] != decVerifyVal[i]) {
        ok = false;
        break;
      }
    }
    if (!ok) {
      throw const StatementWrongPasswordException(
        'Incorrect Excel statement password. Please try again.',
      );
    }

    final kUnlock =
        _agileDeriveKey(hBase, blockKeyValue, pwHashAlg, pwKeyBits ~/ 8);
    final pkgKey = _aesCbcDecrypt(kUnlock, pwIv, encKeyValue)
        .sublist(0, int.parse(keyDataEl.getAttribute('keyBits') ?? '256') ~/ 8);

    if (encPkg.length < 8) {
      throw const FormatException('Corrupt EncryptedPackage stream.');
    }
    final totalSize =
        ByteData.sublistView(encPkg, 0, 8).getUint64(0, Endian.little);
    final out = BytesBuilder(copy: false);
    const segmentSize = 4096;
    int offset = 8;
    int segIndex = 0;

    while (offset < encPkg.length) {
      final end = (offset + segmentSize <= encPkg.length)
          ? offset + segmentSize
          : encPkg.length;
      final chunk = Uint8List.sublistView(encPkg, offset, end);
      final idxBytes = Uint8List(4);
      ByteData.sublistView(idxBytes).setUint32(0, segIndex, Endian.little);
      final segIv = _fitLength(
        _hashBytes(
            keyDataHash, Uint8List.fromList([...keyDataSalt, ...idxBytes])),
        blockSize,
      );
      out.add(_aesCbcDecrypt(pkgKey, segIv, chunk));
      offset = end;
      segIndex++;
    }

    final rawOut = out.toBytes();
    final trimmed = rawOut.length > totalSize
        ? Uint8List.sublistView(rawOut, 0, totalSize)
        : rawOut;
    if (trimmed.length < 4 || trimmed[0] != 0x50 || trimmed[1] != 0x4B) {
      throw const StatementWrongPasswordException(
        'Could not verify decrypted workbook contents.',
      );
    }
    return trimmed;
  }

  static Uint8List _utf16Le(String s) {
    final units = s.codeUnits;
    final out = Uint8List(units.length * 2);
    final bd = ByteData.sublistView(out);
    for (int i = 0; i < units.length; i++) {
      bd.setUint16(i * 2, units[i], Endian.little);
    }
    return out;
  }

  static Uint8List _hashBytes(String alg, List<int> data) {
    final upper = alg.toUpperCase();
    final crypto.Hash h;
    if (upper.contains('512')) {
      h = crypto.sha512;
    } else if (upper.contains('384')) {
      h = crypto.sha384;
    } else if (upper.contains('256')) {
      h = crypto.sha256;
    } else {
      h = crypto.sha1;
    }
    return Uint8List.fromList(h.convert(data).bytes);
  }

  static Uint8List _agileInitialHash(
    String password,
    Uint8List salt,
    String alg,
    int spinCount,
  ) {
    final pwBytes = _utf16Le(password);
    var h = _hashBytes(alg, [...salt, ...pwBytes]);
    final buf = Uint8List(4 + h.length);
    final bd = ByteData.sublistView(buf);
    for (int i = 0; i < spinCount; i++) {
      bd.setUint32(0, i, Endian.little);
      buf.setRange(4, buf.length, h);
      h = _hashBytes(alg, buf);
    }
    return h;
  }

  static Uint8List _agileDeriveKey(
    Uint8List hBase,
    List<int> blockKey,
    String alg,
    int keyLen,
  ) {
    final digest = _hashBytes(alg, [...hBase, ...blockKey]);
    return _fitLength(digest, keyLen);
  }

  static Uint8List _fitLength(Uint8List src, int len) {
    final out = Uint8List(len);
    final copyLen = src.length < len ? src.length : len;
    out.setRange(0, copyLen, src);
    return out;
  }

  static Uint8List _aesCbcDecrypt(
    Uint8List key,
    Uint8List iv,
    Uint8List cipher,
  ) {
    final blockLen = (cipher.length ~/ 16) * 16;
    final cbc = CBCBlockCipher(AESEngine())
      ..init(false, ParametersWithIV(KeyParameter(key), iv));
    final out = Uint8List(blockLen);
    for (int offset = 0; offset < blockLen; offset += 16) {
      cbc.processBlock(cipher, offset, out, offset);
    }
    return out;
  }
}

class _OleReader {
  static const int _endOfChain = 0xFFFFFFFE;
  static const int _freeSect = 0xFFFFFFFF;

  final Uint8List _bytes;
  final ByteData _bd;
  late final int _sectorSize;
  late final int _miniSectorSize;
  late final int _miniCutoff;
  late final List<int> _fat;
  late final List<int> _miniFat;
  late final Uint8List _miniStream;
  final List<_OleEntry> _entries = [];

  _OleReader(this._bytes) : _bd = ByteData.sublistView(_bytes) {
    _sectorSize = 1 << _bd.getUint16(30, Endian.little);
    _miniSectorSize = 1 << _bd.getUint16(32, Endian.little);
    final firstDirSector = _bd.getUint32(48, Endian.little);
    _miniCutoff = _bd.getUint32(56, Endian.little);
    final firstMiniFatSector = _bd.getUint32(60, Endian.little);
    final numMiniFatSectors = _bd.getUint32(64, Endian.little);
    final firstDifatSector = _bd.getUint32(68, Endian.little);
    final numDifatSectors = _bd.getUint32(72, Endian.little);

    // Collect FAT sector IDs from header DIFAT (109 entries) + DIFAT chain
    final fatSectors = <int>[];
    for (int i = 0; i < 109; i++) {
      final sid = _bd.getUint32(76 + i * 4, Endian.little);
      if (sid != _freeSect && sid < 0xFFFFFFFA) fatSectors.add(sid);
    }
    int difatSid = firstDifatSector;
    for (int d = 0; d < numDifatSectors && difatSid < 0xFFFFFFFA; d++) {
      final sec = _readRawSector(difatSid);
      final sbd = ByteData.sublistView(sec);
      final entriesPerSec = (_sectorSize ~/ 4) - 1;
      for (int i = 0; i < entriesPerSec; i++) {
        final sid = sbd.getUint32(i * 4, Endian.little);
        if (sid != _freeSect && sid < 0xFFFFFFFA) fatSectors.add(sid);
      }
      difatSid = sbd.getUint32(entriesPerSec * 4, Endian.little);
    }

    // Build FAT table
    final fat = <int>[];
    for (final sid in fatSectors) {
      final sec = _readRawSector(sid);
      final sbd = ByteData.sublistView(sec);
      for (int i = 0; i < _sectorSize; i += 4) {
        fat.add(sbd.getUint32(i, Endian.little));
      }
    }
    _fat = fat;

    // Build MiniFAT table
    final miniFat = <int>[];
    if (numMiniFatSectors > 0 && firstMiniFatSector < 0xFFFFFFFA) {
      final mfBytes = _readChain(firstMiniFatSector, _fat);
      final mbd = ByteData.sublistView(mfBytes);
      for (int i = 0; i + 4 <= mfBytes.length; i += 4) {
        miniFat.add(mbd.getUint32(i, Endian.little));
      }
    }
    _miniFat = miniFat;

    // Read directory entries
    final dirBytes = _readChain(firstDirSector, _fat);
    final dbd = ByteData.sublistView(dirBytes);
    for (int off = 0; off + 128 <= dirBytes.length; off += 128) {
      final nameLen = dbd.getUint16(off + 64, Endian.little);
      final type = dirBytes[off + 66];
      if (type == 0 || nameLen < 2) continue;
      final charCount = ((nameLen - 2) ~/ 2).clamp(0, 31);
      final chars = <int>[];
      for (int c = 0; c < charCount; c++) {
        chars.add(dbd.getUint16(off + c * 2, Endian.little));
      }
      final name = String.fromCharCodes(chars);
      final startSect = dbd.getUint32(off + 116, Endian.little);
      final sizeLow = dbd.getUint32(off + 120, Endian.little);
      _entries.add(_OleEntry(
          name: name, type: type, startSect: startSect, size: sizeLow));
    }

    final rootEntry = _entries.where((e) => e.type == 5).firstOrNull;
    if (rootEntry != null && rootEntry.startSect < 0xFFFFFFFA) {
      _miniStream =
          _readChain(rootEntry.startSect, _fat, maxLen: rootEntry.size);
    } else {
      _miniStream = Uint8List(0);
    }
  }

  Uint8List? readStream(String name) {
    final entry = _entries
        .where((e) => e.type == 2 && e.name.toLowerCase() == name.toLowerCase())
        .firstOrNull;
    if (entry == null) return null;
    if (entry.size < _miniCutoff && _miniStream.isNotEmpty) {
      final out = BytesBuilder(copy: false);
      int sid = entry.startSect;
      int safety = 0;
      while (sid < 0xFFFFFFFA && sid != _endOfChain && safety < 100000) {
        final start = sid * _miniSectorSize;
        if (start + _miniSectorSize <= _miniStream.length) {
          out.add(Uint8List.sublistView(
              _miniStream, start, start + _miniSectorSize));
        }
        sid = sid < _miniFat.length ? _miniFat[sid] : _endOfChain;
        safety++;
      }
      final full = out.toBytes();
      return full.length > entry.size
          ? Uint8List.sublistView(full, 0, entry.size)
          : full;
    }
    return _readChain(entry.startSect, _fat, maxLen: entry.size);
  }

  Uint8List _readRawSector(int sid) {
    final offset = 512 + sid * _sectorSize;
    if (offset < 0 || offset >= _bytes.length) return Uint8List(0);
    final end = (offset + _sectorSize <= _bytes.length)
        ? offset + _sectorSize
        : _bytes.length;
    return Uint8List.sublistView(_bytes, offset, end);
  }

  Uint8List _readChain(int startSid, List<int> fat, {int? maxLen}) {
    final out = BytesBuilder(copy: false);
    int sid = startSid;
    int safety = 0;
    while (sid < 0xFFFFFFFA && sid != _endOfChain && safety < 500000) {
      out.add(_readRawSector(sid));
      sid = sid < fat.length ? fat[sid] : _endOfChain;
      safety++;
    }
    final full = out.toBytes();
    if (maxLen != null && full.length > maxLen) {
      return Uint8List.sublistView(full, 0, maxLen);
    }
    return full;
  }
}

class _OleEntry {
  final String name;
  final int type;
  final int startSect;
  final int size;
  const _OleEntry({
    required this.name,
    required this.type,
    required this.startSect,
    required this.size,
  });
}
