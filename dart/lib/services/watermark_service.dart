import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

class WatermarkService {
  /// 画像バイト列に説明テキストのウォーターマークを描画して PNG バイト列として返す
  Future<Uint8List> addWatermark({
    required Uint8List imageBytes,
    required List<String> lines,
  }) async {
    final visibleLines =
        lines.map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
    if (visibleLines.isEmpty) {
      return imageBytes;
    }

    final codec = await ui.instantiateImageCodec(imageBytes);
    final frame = await codec.getNextFrame();
    final ui.Image original = frame.image;

    final int width = original.width;
    final int height = original.height;

    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(
      recorder,
      Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    );

    // 元画像を描画
    canvas.drawImage(original, Offset.zero, Paint());

    // 画像サイズに応じてフォントサイズと余白を調整
    final double fontSize = (width * 0.028).clamp(14.0, 42.0);
    final double padding = (fontSize * 0.7).clamp(10.0, 28.0);
    final double margin = (fontSize * 0.6).clamp(8.0, 24.0);

    final textPainter = TextPainter(
      text: TextSpan(
        text: visibleLines.join('\n'),
        style: TextStyle(
          color: Colors.white,
          fontSize: fontSize,
          fontWeight: FontWeight.bold,
          height: 1.35,
          shadows: const [
            Shadow(
              offset: Offset(1, 1),
              blurRadius: 2,
              color: Colors.black87,
            ),
          ],
        ),
      ),
      textDirection: ui.TextDirection.ltr,
      textAlign: TextAlign.left,
    );

    final double maxTextWidth = (width - (margin * 2) - (padding * 2))
        .clamp(120.0, width.toDouble());
    textPainter.layout(maxWidth: maxTextWidth);

    final double boxWidth = textPainter.width + padding * 2;
    final double boxHeight = textPainter.height + padding * 2;
    final double boxLeft = (width - boxWidth - margin).clamp(margin, width.toDouble());
    final double boxTop = (height - boxHeight - margin).clamp(margin, height.toDouble());

    final bgRect = RRect.fromRectAndRadius(
      Rect.fromLTWH(boxLeft, boxTop, boxWidth, boxHeight),
      const Radius.circular(8),
    );
    canvas.drawRRect(
      bgRect,
      Paint()..color = Colors.black.withOpacity(0.62),
    );

    textPainter.paint(
      canvas,
      Offset(boxLeft + padding, boxTop + padding),
    );

    final picture = recorder.endRecording();
    final ui.Image watermarked = await picture.toImage(width, height);
    final ByteData? byteData =
        await watermarked.toByteData(format: ui.ImageByteFormat.png);

    original.dispose();
    watermarked.dispose();

    if (byteData == null) {
      return imageBytes;
    }
    return byteData.buffer.asUint8List();
  }
}
