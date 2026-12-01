import 'package:drift/drift.dart';
import '../data/local_db/database.dart';

/// Preserve the GPS encounter identity while exposing uniquely associated
/// context photos on its sensor event. Association is not ground truth.
Selectable<CameraCapture> eventEvidenceQuery(AppDatabase db, int eventId) =>
    db.customSelect('''
      SELECT c.* FROM camera_captures c
      LEFT JOIN event_records e ON e.id = c.linked_event_id
      WHERE c.linked_event_id = ? OR (
        json_valid(e.computed_parameters) AND
        json_extract(e.computed_parameters, '\$.photo_evidence.sensor_event_id') = ?
      )
      ORDER BY c.captured_at_utc, c.sequence_no
    ''', variables: [Variable(eventId), Variable(eventId)],
      readsFrom: {db.cameraCaptures, db.eventRecords})
    .map((row) => db.cameraCaptures.map(row.data));
