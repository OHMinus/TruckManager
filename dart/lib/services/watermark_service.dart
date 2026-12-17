import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

class WatermarkService {
  /// 画像バイト列の右下に説明テキストのウォーターマークを描画して PNG バイト列として返す。
  ///
  /// [lines] に空でない行が存在しない場合は元の [imageBytes] をそのまま返す。
  ///
  /// - [imageBytes]: ウォーターマークを重畳する元画像のバイト列。
  /// - [lines]: ウォーターマークとして描画するテキスト行のリスト。
  ///
  /// 戻り値: ウォーターマーク描画後の PNG 画像バイト列。エンコード失敗時は元画像バイト列。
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
      Paint()..color = Colors.black.withValues(alpha: 0.62),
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

  /// 正規化座標（`0.0`〜`1.0`）で画像を切り抜き、PNG バイト列として返す。
  ///
  /// - [imageBytes]: 切り抜き対象となる元画像のバイト列。
  /// - [normalizedRect]: 元画像に対する `0.0`〜`1.0` の正規化切り抜き矩形。
  /// - [maxWidth]: 出力画像の最大幅（ピクセル）。指定幅を超える場合は縦横比を維持して縮小する。
  ///
  /// 戻り値: 切り抜き・リサイズ後の PNG 画像バイト列。エンコード失敗時は元画像バイト列。
  Future<Uint8List> cropImage({
    required Uint8List imageBytes,
    required Rect normalizedRect,
    int? maxWidth,
  }) async {
    final ui.Codec codec = await ui.instantiateImageCodec(imageBytes);
    ui.Image? original;
    ui.Image? cropped;
    try {
      final frame = await codec.getNextFrame();
      original = frame.image;

      final int imgW = original.width;
      final int imgH = original.height;

      final double normLeft = normalizedRect.left.clamp(0.0, 1.0);
      final double normTop = normalizedRect.top.clamp(0.0, 1.0);
      final double normRight = normalizedRect.right.clamp(0.0, 1.0);
      final double normBottom = normalizedRect.bottom.clamp(0.0, 1.0);

      final double srcLeft = (normLeft * imgW).clamp(0.0, (imgW - 1).toDouble());
      final double srcTop = (normTop * imgH).clamp(0.0, (imgH - 1).toDouble());
      final double srcRight =
          (normRight * imgW).clamp(srcLeft + 1.0, imgW.toDouble());
      final double srcBottom =
          (normBottom * imgH).clamp(srcTop + 1.0, imgH.toDouble());

      final double srcW = (srcRight - srcLeft).clamp(1.0, imgW.toDouble());
      final double srcH = (srcBottom - srcTop).clamp(1.0, imgH.toDouble());

      int dstW = srcW.round().clamp(1, imgW);
      int dstH = srcH.round().clamp(1, imgH);
      if (maxWidth != null && dstW > maxWidth && maxWidth > 0) {
        final double scale = maxWidth / dstW;
        dstW = maxWidth;
        dstH = (dstH * scale).round().clamp(1, imgH);
      }

      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(
        recorder,
        Rect.fromLTWH(0, 0, dstW.toDouble(), dstH.toDouble()),
      );
      canvas.drawImageRect(
        original,
        Rect.fromLTWH(srcLeft, srcTop, srcW, srcH),
        Rect.fromLTWH(0, 0, dstW.toDouble(), dstH.toDouble()),
        Paint()..filterQuality = FilterQuality.high,
      );

      final picture = recorder.endRecording();
      cropped = await picture.toImage(dstW, dstH);
      final ByteData? byteData =
          await cropped.toByteData(format: ui.ImageByteFormat.png);
      return byteData?.buffer.asUint8List() ?? imageBytes;
    } finally {
      cropped?.dispose();
      original?.dispose();
      codec.dispose();
    }
  }

  /// 必要に応じて切り抜き・リサイズした画像の下部に、領収書情報フッターを付けて PNG バイト列で返す。
  ///
  /// - [imageBytes]: 元画像のバイト列。
  /// - [lines]: 画像下部のフッター領域に描画するテキスト行のリスト。
  /// - [normalizedCropRect]: 切り抜きを行う場合の正規化矩形（`null` の場合は画像全体を使用）。
  /// - [maxWidth]: 出力画像の最大幅（ピクセル、既定値は `1000`）。
  ///
  /// 戻り値: フッターを合成した PNG 画像バイト列。描画行が空の場合はベース画像バイト列。
  Future<Uint8List> buildReceiptImage({
    required Uint8List imageBytes,
    required List<String> lines,
    Rect? normalizedCropRect,
    int maxWidth = 1000,
  }) async {
    final visibleLines =
        lines.map((e) => e.trim()).where((e) => e.isNotEmpty).toList();

    final Uint8List baseBytes = normalizedCropRect != null
        ? await cropImage(
            imageBytes: imageBytes,
            normalizedRect: normalizedCropRect,
            maxWidth: maxWidth,
          )
        : await cropImage(
            imageBytes: imageBytes,
            normalizedRect: const Rect.fromLTWH(0, 0, 1, 1),
            maxWidth: maxWidth,
          );

    if (visibleLines.isEmpty) {
      return baseBytes;
    }

    final ui.Codec codec = await ui.instantiateImageCodec(baseBytes);
    ui.Image? baseImage;
    ui.Image? combined;
    try {
      final frame = await codec.getNextFrame();
      baseImage = frame.image;

      final int imgW = baseImage.width;
      final int imgH = baseImage.height;

      final double fontSize = (imgW * 0.026).clamp(13.0, 26.0);
      final double hPad = (fontSize * 0.9).clamp(12.0, 24.0);
      final double vPad = (fontSize * 0.75).clamp(10.0, 20.0);

      final textPainter = TextPainter(
        text: TextSpan(
          text: visibleLines.join('\n'),
          style: TextStyle(
            color: const Color(0xFF0F172A),
            fontSize: fontSize,
            fontWeight: FontWeight.w600,
            height: 1.4,
          ),
        ),
        textDirection: ui.TextDirection.ltr,
        textAlign: TextAlign.left,
      );

      final double maxTextWidth =
          (imgW - hPad * 2).clamp(100.0, imgW.toDouble());
      textPainter.layout(maxWidth: maxTextWidth);

      final int footerH = (textPainter.height + vPad * 2).ceil();
      final int totalH = imgH + footerH;

      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(
        recorder,
        Rect.fromLTWH(0, 0, imgW.toDouble(), totalH.toDouble()),
      );

      canvas.drawRect(
        Rect.fromLTWH(0, 0, imgW.toDouble(), totalH.toDouble()),
        Paint()..color = Colors.white,
      );
      canvas.drawImage(baseImage, Offset.zero, Paint());

      canvas.drawRect(
        Rect.fromLTWH(0, imgH.toDouble(), imgW.toDouble(), footerH.toDouble()),
        Paint()..color = const Color(0xFFF8FAFC),
      );
      canvas.drawLine(
        Offset(0, imgH.toDouble()),
        Offset(imgW.toDouble(), imgH.toDouble()),
        Paint()
          ..color = const Color(0xFFCBD5E1)
          ..strokeWidth = 2.0,
      );

      textPainter.paint(
        canvas,
        Offset(hPad, imgH.toDouble() + vPad),
      );

      final picture = recorder.endRecording();
      combined = await picture.toImage(imgW, totalH);
      final ByteData? byteData =
          await combined.toByteData(format: ui.ImageByteFormat.png);
      return byteData?.buffer.asUint8List() ?? baseBytes;
    } finally {
      combined?.dispose();
      baseImage?.dispose();
      codec.dispose();
    }
  }
}
