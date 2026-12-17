import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:poultry_mobile/shared/widgets/modern_ui.dart';

/// اختبارات `PendingSyncBadge` — أول اختبارات `apps/mobile`.
///
/// الشارة هي السطح الوحيد الذي يرى العامل منه حالة المزامنة، وهي صامتة
/// تماماً عند `pendingCount == 0` بالتصميم. لذا المطلوب إثبات الحدّين:
/// ألّا تظهر بلا عمل معلّق (وإلا صارت ضجيجاً دائماً)، وألّا تختفي حين يكون
/// هناك ما ينتظر (وإلا ظنّ العامل أن يومه وصل الخادم).
void main() {
  Widget host(Widget child) => MaterialApp(
        home: Scaffold(appBar: AppBar(actions: [child])),
      );

  group('PendingSyncBadge — الظهور عند الحاجة فقط', () {
    testWidgets('لا تُرسم إطلاقاً عند صفر معلّق وغير مُزامنة', (tester) async {
      await tester.pumpWidget(host(
        const PendingSyncBadge(pendingCount: 0),
      ));

      // `SizedBox.shrink()` — لا نص ولا أيقونة ولا حاوية.
      expect(find.byType(SizedBox), findsWidgets);
      expect(find.text('سجل بانتظار المزامنة'), findsNothing);
      expect(find.byIcon(Icons.cloud_upload_outlined), findsNothing);
      expect(find.byType(CircularProgressIndicator), findsNothing);
    });

    testWidgets('تظهر عند وجود سجل معلّق واحد بصيغة المفرد', (tester) async {
      await tester.pumpWidget(host(
        const PendingSyncBadge(pendingCount: 1),
      ));

      expect(find.text('سجل بانتظار المزامنة'), findsOneWidget);
      expect(find.byIcon(Icons.cloud_upload_outlined), findsOneWidget);
    });

    testWidgets('تظهر بالجمع ومعه العدد عند تعدد السجلات', (tester) async {
      await tester.pumpWidget(host(
        const PendingSyncBadge(pendingCount: 7),
      ));

      // العدد نفسه يجب أن يُقرأ: «سجلات معلّقة» بلا رقم لا تخبر العامل شيئاً.
      expect(find.text('7 سجلات بانتظار المزامنة'), findsOneWidget);
    });

    testWidgets('تظهر أثناء المزامنة ولو كان العدّاد صفراً', (tester) async {
      // لحظة الإرسال قد تُفرَّغ القائمة قبل انتهاء الشبكة؛ إخفاء الشارة
      // هنا يوهم العامل بأن العمل انتهى بينما هو جارٍ.
      await tester.pumpWidget(host(
        const PendingSyncBadge(pendingCount: 0, isSyncing: true),
      ));

      expect(find.text('جارٍ الإرسال'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
    });

    testWidgets('أثناء المزامنة تُستبدل أيقونة الرفع بمؤشر دوّار', (tester) async {
      await tester.pumpWidget(host(
        const PendingSyncBadge(pendingCount: 3, isSyncing: true),
      ));

      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.byIcon(Icons.cloud_upload_outlined), findsNothing);
      // عدّاد السجلات لا يُعرض أثناء الإرسال — النص يقول «جارٍ الإرسال» فقط.
      expect(find.text('3 سجلات بانتظار المزامنة'), findsNothing);
    });
  });

  group('PendingSyncBadge — التفاعل', () {
    testWidgets('النقر يستدعي onTap', (tester) async {
      var taps = 0;
      await tester.pumpWidget(host(
        PendingSyncBadge(pendingCount: 2, onTap: () => taps++),
      ));

      await tester.tap(find.byType(InkWell));
      await tester.pump();

      expect(taps, 1);
    });

    testWidgets('onTap == null لا يرمي عند النقر', (tester) async {
      await tester.pumpWidget(host(
        const PendingSyncBadge(pendingCount: 2),
      ));

      await tester.tap(find.byType(InkWell));
      await tester.pump();

      // مجرد الوصول إلى هنا بلا استثناء هو المطلوب.
      expect(find.text('2 سجلات بانتظار المزامنة'), findsOneWidget);
    });

    testWidgets('التلميح الافتراضي عربي وواضح', (tester) async {
      await tester.pumpWidget(host(
        const PendingSyncBadge(pendingCount: 1),
      ));

      final tooltip = tester.widget<Tooltip>(find.byType(Tooltip));
      expect(tooltip.message, 'سجلات بانتظار المزامنة');
    });

    testWidgets('التلميح المخصّص يتجاوز الافتراضي', (tester) async {
      await tester.pumpWidget(host(
        const PendingSyncBadge(
          pendingCount: 1,
          tooltip: 'انقر للمزامنة الآن',
        ),
      ));

      final tooltip = tester.widget<Tooltip>(find.byType(Tooltip));
      expect(tooltip.message, 'انقر للمزامنة الآن');
    });
  });

  group('PendingSyncBadge — عدّ سلبي لا يُظهر شيئاً', () {
    testWidgets('عدّاد سالب يُعامل كصفر', (tester) async {
      // حماية من خطأ حسابي في المصدر: شارة بعدد سالب أسوأ من عدم وجود شارة.
      await tester.pumpWidget(host(
        const PendingSyncBadge(pendingCount: -3),
      ));

      expect(find.text('سجل بانتظار المزامنة'), findsNothing);
      expect(find.byIcon(Icons.cloud_upload_outlined), findsNothing);
    });
  });
}
