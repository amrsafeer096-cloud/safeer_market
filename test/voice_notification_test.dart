import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:safeer_market/features/admin/presentation/widgets/voice_notification_controls.dart';
import 'package:safeer_market/services/order_voice_announcement_formatter.dart';
import 'package:safeer_market/services/voice_notification_service.dart';
import 'package:safeer_market/services/voice_speech.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('default spoken lines stay short and omit the order number', () {
    expect(
      OrderVoiceAnnouncementFormatter.spokenName('عمرو عبدالله محمد علي'),
      'عمرو عبدالله',
    );
    expect(
      OrderVoiceAnnouncementFormatter.itemSubstituted(actor: 'أحمد محمود السيد'),
      'تبديل صنف، بواسطة أحمد محمود',
    );
    expect(OrderVoiceAnnouncementFormatter.testSample, 'تبديل صنف، بواسطة أحمد');
    expect(OrderVoiceAnnouncementFormatter.newOrder(), 'طلب جديد');
    expect(
      OrderVoiceAnnouncementFormatter.itemAdded(actor: 'سارة'),
      'إضافة صنف، بواسطة سارة',
    );
    expect(
      OrderVoiceAnnouncementFormatter.substituteRejected(actor: 'منى حسن'),
      'رفض البديل، إحضار الصنف الأصلي، بواسطة منى حسن',
    );
  });

  test('preparer hears only their own order updates', () {
    const event = OrderVoiceEvent(
      key: 'add:1',
      orderId: '1',
      kind: OrderVoiceKind.itemAdded,
      actorName: 'سارة',
      preparerName: 'محمود',
      orderNum: '104',
    );
    expect(
      OrderVoiceRouter.phraseFor(
        event: event,
        staffName: 'كريم',
        staffId: 'p2',
        reception: false,
        preparer: true,
        announcePrepStart: false,
      ),
      isNull,
    );
    expect(
      OrderVoiceRouter.phraseFor(
        event: event,
        staffName: 'محمود',
        staffId: 'p1',
        reception: false,
        preparer: true,
        announcePrepStart: false,
      )?.text,
      'إضافة صنف، بواسطة سارة',
    );
    expect(
      OrderVoiceRouter.phraseFor(
        event: event,
        staffName: 'سارة',
        staffId: 't1',
        reception: true,
        preparer: false,
        announcePrepStart: false,
      ),
      isNull,
    );
  });

  test('female browser voices are never selected', () {
    const hoda = DetectedVoice(
      id: 'hoda',
      name: 'Microsoft Hoda - Arabic (Egypt)',
      lang: 'ar-EG',
    );
    const shakir =
        DetectedVoice(id: 'shakir', name: 'Microsoft Shakir', lang: 'ar-EG');
    expect(ArabicVoicePicker.best([hoda]), isNull);
    expect(ArabicVoicePicker.best([hoda, shakir])?.id, 'shakir');
    expect(ArabicVoicePicker.looksFemale(hoda), isTrue);
    expect(ArabicVoicePicker.label(shakir), contains('رجل'));
  });

  test('order diff announces a new pending order once', () {
    final diff = OrderVoiceDiff();
    final first = [
      {
        'id': 'o1',
        'status': 'pending',
        'order_source': 'app',
        'fujitsu_order_id': '55',
        'order_items': [
          {'count': 2},
        ],
      },
    ];
    expect(diff.diff(first), isEmpty);
    final second = [
      ...first,
      {
        'id': 'o2',
        'status': 'pending',
        'order_source': 'phone',
        'fujitsu_order_id': '77',
        'order_items': [
          {'count': 1},
        ],
      },
    ];
    final events = diff.diff(second);
    expect(events, hasLength(1));
    expect(events.single.kind, OrderVoiceKind.newOrder);
    expect(
      OrderVoiceRouter.phraseFor(
        event: events.single,
        staffName: 'نورا',
        staffId: 't1',
        reception: true,
        preparer: false,
        announcePrepStart: false,
      )?.text,
      'طلب جديد',
    );
  });

  testWidgets('voice dialog stays male-only and omits the order number by default',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.binding.setSurfaceSize(const Size(420, 860));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () => showVoiceNotificationSettings(context),
            child: const Text('open-voice'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open-voice'));
    await tester.pumpAndSettle();
    expect(find.text('Microsoft Hoda - Arabic (Egypt)'), findsNothing);
    expect(find.textContaining('فقط Hoda النسائي'), findsOneWidget);
    expect(find.text('j8wyJ8v7bFg37O0sIkVe'), findsOneWidget);
    expect(find.text('تجربة الصوت'), findsOneWidget);
    final orderSwitch = tester.widget<SwitchListTile>(
      find.widgetWithText(SwitchListTile, 'ذكر رقم الأوردر في الصوت'),
    );
    expect(orderSwitch.value, isFalse);
  });
}
