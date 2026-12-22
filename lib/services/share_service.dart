import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';

/// Shares local files reliably across Android release builds and other platforms.
class ShareService {
  ShareService._();

  static const MethodChannel _channel =
      MethodChannel('com.ledgerlens.app/share');

  /// Shares [filePath] with optional [mimeType], [name], [subject], and [text].
  ///
  /// Uses a direct Android FileProvider + Intent.ACTION_SEND channel on Android
  /// to avoid release-mode native crashes in `share_plus`'s PendingIntent flow,
  /// and falls back to `Share.shareXFiles` on other platforms.
  static Future<ShareResult> shareFile({
    required String filePath,
    required String mimeType,
    String? name,
    String? subject,
    String? text,
  }) async {
    if (!kIsWeb && Platform.isAndroid) {
      await _channel.invokeMethod<bool>('shareFile', <String, dynamic>{
        'path': filePath,
        'mimeType': mimeType,
        'name': name,
        'subject': subject,
        'text': text,
      });
      return const ShareResult('', ShareResultStatus.success);
    }

    return Share.shareXFiles(
      [
        XFile(
          filePath,
          mimeType: mimeType,
          name: name,
        ),
      ],
      subject: subject,
      text: text,
    );
  }
}
