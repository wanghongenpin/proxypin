/*
 * Copyright 2026 Hongen Wang All rights reserved.
 *
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *      https://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */

import 'package:flutter/material.dart';
import 'package:qr_flutter/qr_flutter.dart';

/// Script console output.
///
/// A log entry marked as QR by the script console is rendered as a QR code.
/// Tap the code to enlarge it.
class ScriptLogOutput extends StatelessWidget {
  final String output;
  final Color? color;
  final bool isQr;
  final double qrSize;
  final bool showQrData;
  final int? maxLines;
  final TextOverflow? overflow;

  const ScriptLogOutput(
    this.output, {
    super.key,
    this.color,
    this.isQr = false,
    this.qrSize = 150,
    this.showQrData = true,
    this.maxLines,
    this.overflow,
  });

  /// Returns [data] when it can be encoded as a QR code, otherwise `null`.
  static String? validQrData(String data) {
    if (data.isEmpty) {
      return null;
    }

    try {
      final qrCode = QrCode.fromData(data: data, errorCorrectLevel: QrErrorCorrectLevel.L);
      // fromData only chooses a version; reading dataCache performs the actual
      // capacity check and throws InputTooLongException when the data is too long.
      // ignore: invalid_use_of_internal_member
      qrCode.dataCache;
      return data;
    } catch (_) {
      // The data exceeds QR capacity or cannot be encoded; show it as text.
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final qrData = isQr ? validQrData(output) : null;
    if (qrData == null) {
      final style = TextStyle(fontSize: 13, color: color);
      if (maxLines != null) {
        return Text(output, maxLines: maxLines, overflow: overflow, style: style);
      }
      return SelectableText(output, style: style);
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (showQrData) ...[
            SelectableText(qrData, style: TextStyle(fontSize: 12, color: color ?? Colors.grey.shade700)),
            const SizedBox(height: 6),
          ],
          MouseRegion(
            cursor: SystemMouseCursors.click,
            child: GestureDetector(
              onTap: () => _showEnlargedQr(context, qrData),
              child: Container(
                padding: const EdgeInsets.all(6),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: Colors.grey.withValues(alpha: 0.3)),
                ),
                child: QrImageView(
                  data: qrData,
                  version: QrVersions.auto,
                  errorCorrectionLevel: QrErrorCorrectLevel.L,
                  size: qrSize,
                  padding: const EdgeInsets.all(4),
                  backgroundColor: Colors.white,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _showEnlargedQr(BuildContext context, String data) {
    showDialog<void>(
      context: context,
      builder: (dialogContext) {
        return Dialog(
          backgroundColor: Colors.white,
          insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 360),
            child: SingleChildScrollView(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Align(
                      alignment: Alignment.centerRight,
                      child: IconButton(
                        visualDensity: VisualDensity.compact,
                        tooltip: MaterialLocalizations.of(dialogContext).closeButtonTooltip,
                        onPressed: () => Navigator.of(dialogContext).pop(),
                        icon: const Icon(Icons.close, color: Colors.black54),
                      ),
                    ),
                    QrImageView(
                      data: data,
                      version: QrVersions.auto,
                      errorCorrectionLevel: QrErrorCorrectLevel.L,
                      size: 260,
                      backgroundColor: Colors.white,
                    ),
                    const SizedBox(height: 12),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 120),
                      child: SingleChildScrollView(
                        child: SelectableText(
                          data,
                          textAlign: TextAlign.center,
                          style: const TextStyle(color: Colors.black87, fontSize: 12),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
