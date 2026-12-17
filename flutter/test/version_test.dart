import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:svitlo/main.dart';

void main() {
  test('isNewerVersion', () {
    expect(isNewerVersion('1.0.1', '1.0.0'), isTrue);
    expect(isNewerVersion('1.2.10', '1.2.9'), isTrue);
    expect(isNewerVersion('2.0', '1.9.9'), isTrue);
    expect(isNewerVersion('1.0.0', '1.0.0'), isFalse);
    expect(isNewerVersion('1.0', '1.0.0'), isFalse);
    expect(isNewerVersion('1.0.0', '1.0.1'), isFalse);
  });

  test('groupRows merges adjacent slots with the same status', () {
    const rows = [
      ScheduleRow(hours: '08-00 10-30', queues: ['1(1,2)']),
      ScheduleRow(hours: '10-30 13-00', queues: ['2(1,2)']),
      ScheduleRow(hours: '13-00 14-00', queues: []),
      ScheduleRow(hours: '14-00 16-00', queues: ['3(1,2)']),
      ScheduleRow(hours: '16-00 17-30', queues: ['1(1,2)']),
      ScheduleRow(hours: '17-30 20-00', queues: ['1(1,2)', '2(1,2)']),
      ScheduleRow(hours: '20-00 21-00', queues: []),
    ];
    final grouped = groupRows('1(1,2)', rows);
    expect(_hours(grouped),
        ['08-00 10-30', '10-30 16-00', '16-00 20-00', '20-00 21-00']);
    expect(grouped.map((r) => slotStatus('1(1,2)', r.queues)).toList(), [
      PowerStatus.off,
      PowerStatus.light,
      PowerStatus.off,
      PowerStatus.light,
    ]);
  });

  test('groupRows does not merge across a gap', () {
    const rows = [
      ScheduleRow(hours: '08-00 10-00', queues: []),
      ScheduleRow(hours: '11-00 12-00', queues: []),
    ];
    expect(_hours(groupRows('1(1,2)', rows)), ['08-00 10-00', '11-00 12-00']);
  });

  test('slotsToRows fills the day with light gaps; 00:00 end is midnight', () {
    final rows = slotsToRows(['07:00-14:00', '17:30-21:00', '23:30-00:00'], '1.1');
    expect(_hours(rows), [
      '00-00 07-00',
      '07-00 14-00',
      '14-00 17-30',
      '17-30 21-00',
      '21-00 23-30',
      '23-30 24-00',
    ]);
    expect(rows.map((r) => slotStatus('1.1', r.queues)).toList(), [
      PowerStatus.light,
      PowerStatus.off,
      PowerStatus.light,
      PowerStatus.off,
      PowerStatus.light,
      PowerStatus.off,
    ]);
    expect(parseHourRange(rows.last.hours), (23 * 60 + 30, 24 * 60));
  });

  test('slotsToRows: no slots — light all day; unsorted and overlapping', () {
    expect(_hours(slotsToRows([], '1.1')), ['00-00 24-00']);
    expect(_hours(slotsToRows(['10:00-12:00', '00:00-03:00', '11:00-13:00'], 'q')),
        ['00-00 03-00', '03-00 10-00', '10-00 12-00', '12-00 13-00', '13-00 24-00']);
  });

  test('parseOutages picks today and tomorrow by weekday', () {
    // Real /api/outages/search response (trimmed); 2026-12-17 is a Thursday.
    final json = jsonDecode('''
{"status":"queue_planned","address_type":"gpv","address_status":null,
 "queue_status":"queue_planned","queues":[{"id":2006,"number":"1.1",
 "outage_type":"planned","schedule":{"tuesday":["02:30-05:30","13:00-20:00",
 "23:30-00:00"],"thursday":["07:00-14:00","17:30-21:00"],
 "wednesday":["07:00-14:00","17:30-21:00"]},"rem":null}]}''');
    final thu = parseOutages(json, DateTime(2026, 12, 17, 10));
    expect(thu.queue, '1.1');
    expect(thu.notice, isNull);
    expect(_hours(thu.today),
        ['00-00 07-00', '07-00 14-00', '14-00 17-30', '17-30 21-00', '21-00 24-00']);
    expect(thu.tomorrow, isEmpty); // no Friday key — nothing planned

    final wed = parseOutages(json, DateTime(2026, 12, 16, 10));
    expect(_hours(wed.tomorrow), _hours(thu.today));

    // Monday: no outages today, Tuesday tomorrow.
    final mon = parseOutages(json, DateTime(2026, 12, 14));
    expect(_hours(mon.today), ['00-00 24-00']);
    expect(mon.tomorrow.first.hours, '00-00 02-30');
  });

  test('parseOutages: region emergency and unknown address', () {
    final e = parseOutages({'status': 'region_emergency', 'queues': []},
        DateTime(2026, 12, 17));
    expect(e.today, isEmpty);
    expect(e.notice, isNotNull);

    final none = parseOutages({'status': 'none', 'message': 'no_outages'},
        DateTime(2026, 12, 17));
    expect(none.queue, '');
    expect(_hours(none.today), ['00-00 24-00']);
  });

  test('parseOutages: empty schedule encoded as a JSON list', () {
    final r = parseOutages({
      'queues': [
        {'number': '2.1', 'schedule': [], 'rem': null}
      ]
    }, DateTime(2026, 12, 17));
    expect(r.queue, '2.1');
    expect(_hours(r.today), ['00-00 24-00']);
    expect(r.tomorrow, isEmpty);
  });
}

List<String> _hours(List<ScheduleRow> rows) => rows.map((r) => r.hours).toList();
