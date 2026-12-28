import 'package:flutter_test/flutter_test.dart';
import 'package:safeer_market/services/order_voice_announcement_formatter.dart';
import 'package:safeer_market/services/voice_notification_service.dart';
import 'package:safeer_market/services/voice_speech.dart';

void main() {
  test('short order numbers and spoken names stay brief', () {
    expect(
      OrderVoiceAnnouncementFormatter.shortOrderNumber({
        'id': 'abcdef12-9999',
        'fujitsu_order_id': '880104',
      }),
      '0104',
    );
    expect(
      OrderVoiceAnnouncementFormatter.spokenName('عمرو عبدالله محمد علي'),
      'عمرو عبدالله',
    );
    expect(
      OrderVoiceAnnouncementFormatter.itemSubstituted(
        orderNum: '104',
        actor: 'أحمد محمود السيد',
        withOrder: true,
      ),
      'تبديل صنف في أوردر 104، بواسطة أحمد محمود',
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
        multipleOrders: true,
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
        multipleOrders: true,
      )?.text,
      'إضافة صنف في أوردر 104، بواسطة سارة',
    );
    expect(
      OrderVoiceRouter.phraseFor(
        event: event,
        staffName: 'سارة',
        staffId: 't1',
        reception: true,
        preparer: false,
        announcePrepStart: false,
        multipleOrders: true,
      ),
      isNull,
    );
  });

  test('male Arabic voices outrank female voices', () {
    const hoda = DetectedVoice(id: 'hoda', name: 'Microsoft Hoda', lang: 'ar-EG');
    const shakir =
        DetectedVoice(id: 'shakir', name: 'Microsoft Shakir', lang: 'ar-EG');
    expect(ArabicVoicePicker.best([hoda, shakir])?.id, 'shakir');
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
      OrderVoiceAnnouncementFormatter.newOrder(second.last),
      'طلب جديد، أوردر رقم 77',
    );
  });
}
