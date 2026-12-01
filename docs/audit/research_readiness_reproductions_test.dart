// Regression checks for the original research-readiness reproductions.
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:ride_sensor_capture/ble/parsers/esp32_watch_parser.dart';
void main() {
 test('legacy acceleration scales consistently through impact magnitudes', () {
  List<int> packet(double z) { final b=ByteData(12); b.setFloat32(8,z,Endian.little); return b.buffer.asUint8List(); }
  final low=Esp32WatchParser.parseEsp32Payload('id','fork',packet(3.9), legacyAccelerationUnit: LegacyAccelerationUnit.gravity)!;
  final high=Esp32WatchParser.parseEsp32Payload('id','fork',packet(4.1), legacyAccelerationUnit: LegacyAccelerationUnit.gravity)!;
  expect(low.accelZ!,greaterThan(38)); expect(high.accelZ!,greaterThan(40));
 });
 test('16-byte device timestamp is preserved', () {
  final b=ByteData(16); b.setUint32(0,123456,Endian.little); b.setFloat32(12,9.81,Endian.little);
  final row=Esp32WatchParser.parseEsp32Payload('id','fork',b.buffer.asUint8List(), legacyAccelerationUnit: LegacyAccelerationUnit.metresPerSecondSquared)!;
  expect(row.timestampMonotonicMicros,123456000);
 });
}
