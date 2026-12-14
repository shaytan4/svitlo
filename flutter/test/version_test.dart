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
  test('parseScheduleTables: labeled tables (method 1)', () {
    const html = '''
<table><tr><td>Години відключення</td><td><p>08-00</p><p>10-00</p></td>
<td><p>10-00</p><p>12-00</p></td></tr>
<tr><td>Черги</td><td><p>1(1,2)</p><p>2(1)</p></td><td>3(1,2)</td></tr></table>
<table><tr><td>14-00 16-00</td></tr><tr><td>5(1)</td></tr></table>
''';
    final t = parseScheduleTables(html);
    expect(t.length, 1);
    expect(_hours(t[0]), ['08-00 10-00', '10-00 12-00']);
    expect(t[0][0].queues, ['1(1,2)', '2(1)']);
    expect(t[0][1].queues, ['3(1,2)']);
  });

  test('parseScheduleTables: unlabeled tables (method 2 fallback)', () {
    const html = '''
<table><tr><td><p>14-30</p><p>16-00</p></td><td><p>16-00</p><p>18-00</p></td></tr>
<tr><td><p>1(1,2)</p><p>5(1)</p></td><td><p>6(2)</p></td></tr></table>
<table><tr><td>Населений пункт</td><td>Назва вулиці</td></tr>
<tr><td>Бориспіль</td><td>Привокзальна</td></tr></table>
<table><tr><td>14-30 16-00</td><td>Примітка</td></tr>
<tr><td>5(1)</td><td>x</td></tr></table>
''';
    final t = parseScheduleTables(html);
    expect(t.length, 1);
    expect(_hours(t[0]), ['14-30 16-00', '16-00 18-00']);
    expect(t[0][0].queues, ['1(1,2)', '5(1)']);
    expect(t[0][1].queues, ['6(2)']);
  });

  test('parseScheduleTables: nothing found', () {
    expect(parseScheduleTables('<table><tr><td>a</td></tr></table>'), isEmpty);
  });
  test('queueMatches: exact vs merged subqueues', () {
    expect(queueMatches('1(1,2)', '1(2)'), isFalse);
    expect(queueMatches('1(1,2)', '1(1,2)'), isTrue);
    expect(queueMatches('1(1,2)', '1(2)', mergeSub: true), isTrue);
    expect(queueMatches('1(1,2)', '1(1)', mergeSub: true), isTrue);
    expect(queueMatches('1(2)', '1(1,2)', mergeSub: true), isTrue);
    expect(queueMatches('1(1)', '1(2)', mergeSub: true), isFalse);
    expect(queueMatches('1(1,2)', '2(1,2)', mergeSub: true), isFalse);
    expect(queueMatches('1(1,2)', '11(1)', mergeSub: true), isFalse);
  });

  test('slotStatus respects mergeSub', () {
    expect(slotStatus('1(1,2)', ['1(2)']), PowerStatus.light);
    expect(slotStatus('1(1,2)', ['1(2)'], mergeSub: true), PowerStatus.off);
    expect(slotStatus('1(1)', ['1(2)'], mergeSub: true), PowerStatus.light);
  });

  test('groupRows merges 1(2) and 1(1,2) slots when mergeSub is on', () {
    const rows = [
      ScheduleRow(hours: '16-00 18-00', queues: ['1(1,2)']),
      ScheduleRow(hours: '18-00 20-00', queues: ['1(2)']),
      ScheduleRow(hours: '20-00 22-00', queues: ['3(1)']),
    ];
    expect(_hours(groupRows('1(1,2)', rows)),
        ['16-00 18-00', '18-00 22-00']);
    expect(_hours(groupRows('1(1,2)', rows, mergeSub: true)),
        ['16-00 20-00', '20-00 22-00']);
  });

  test('groupRows does not merge across a gap even with mergeSub', () {
    const rows = [
      ScheduleRow(hours: '16-00 18-00', queues: ['1(1,2)']),
      ScheduleRow(hours: '19-00 20-00', queues: ['1(2)']),
    ];
    expect(_hours(groupRows('1(1,2)', rows, mergeSub: true)),
        ['16-00 18-00', '19-00 20-00']);
  });
}

List<String> _hours(List<ScheduleRow> rows) => rows.map((r) => r.hours).toList();
