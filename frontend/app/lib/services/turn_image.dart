import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

/// The picture in [bytes] turned clockwise by [quarterTurns], as a PNG. A
/// large photo is made smaller, so its [longest] side fits the phone's memory.
Future<Uint8List> turnedPng(Uint8List bytes, int quarterTurns,
    {int longest = 2400}) async {
  final codec = await ui.instantiateImageCodecWithSize(
    await ui.ImmutableBuffer.fromUint8List(bytes),
    getTargetSize: (width, height) {
      final long = math.max(width, height);
      return ui.TargetImageSize(
          width: long <= longest ? width : (width * longest / long).round());
    },
  );
  final ui.Image image;
  try {
    image = (await codec.getNextFrame()).image;
  } finally {
    codec.dispose();
  }
  final sideways = quarterTurns.isOdd;
  final width = sideways ? image.height : image.width;
  final height = sideways ? image.width : image.height;
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder)
    ..translate(width / 2, height / 2)
    ..rotate(quarterTurns * math.pi / 2)
    ..drawImage(image, ui.Offset(-image.width / 2, -image.height / 2),
        ui.Paint()..filterQuality = ui.FilterQuality.medium);
  final picture = recorder.endRecording();
  try {
    final turned = await picture.toImage(width, height);
    try {
      final data = await turned.toByteData(format: ui.ImageByteFormat.png);
      return data!.buffer.asUint8List();
    } finally {
      turned.dispose();
    }
  } finally {
    picture.dispose();
    image.dispose();
  }
}
