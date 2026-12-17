import 'package:core/core.dart';
import 'package:test/test.dart';

/// اختبارات `UnitCostCalculator` — أُضيفت في المرحلة الرابعة.
///
/// الملف يغطي ما بُني في المرحلة الثالثة بلا اختبار: تحويلات الربطة→الصحن→
/// الكرتون→البيضة، ومعالجة «بلا سعر» التي تفصل بين «صفر» و«لا أعرف».
///
/// المسار الحرج هنا ليس الحساب الصحيح (وهو قسمة) بل **الرفض الصامت**:
/// كل حالة يفشل فيها الأساس يجب أن تعطي `null`/عدّاداً، لا صفراً يُقرأ
/// كأنه تكلفة حقيقية.
void main() {
  group('pricePerUnit — يميّز «لا أعرف» عن «صفر»', () {
    test('قسمة عادية', () {
      expect(UnitCostCalculator.pricePerUnit(amount: 100, units: 4), 25.0);
    });

    test('كمية صفرية تُعيد null لا صفراً (لا قسمة على صفر)', () {
      // صفر هنا خطر: يُقرأ كـ«الوحدة مجانية» فيُكذب تقرير الهامش.
      expect(UnitCostCalculator.pricePerUnit(amount: 100, units: 0), isNull);
    });

    test('مبلغ صفري أو سالب يُعيد null', () {
      expect(UnitCostCalculator.pricePerUnit(amount: 0, units: 5), isNull);
      expect(UnitCostCalculator.pricePerUnit(amount: -50, units: 5), isNull);
    });

    test('اللانهاية ليست رقماً صالحاً', () {
      expect(
        UnitCostCalculator.pricePerUnit(amount: double.infinity, units: 2),
        isNull,
      );
      expect(
        UnitCostCalculator.pricePerUnit(amount: 10, units: double.nan),
        isNull,
      );
    });
  });

  group('cartonPurchaseCosts — سلّم الربطة/الصحن/الكرتون/البيضة', () {
    test('الافتراضيات: الربطة 100 صحن، الكرتون 12 صحناً، الصحن 30 بيضة', () {
      // 500 دولار مقابل 5 ربطات => 100 للربطة => 1 للصحن.
      final c = UnitCostCalculator.cartonPurchaseCosts(
        amount: 500,
        bundles: 5,
      );

      expect(c.perBundle, 100.0);
      expect(c.perTray, 1.0);
      expect(c.perCarton, closeTo(12.0, 1e-9));
      expect(c.perEgg, closeTo(1.0 / 30.0, 1e-9));
      expect(c.isUsable, isTrue);
    });

    test('traysPerBundle من إعدادات المزرعة يتجاوز الافتراضي 100', () {
      // نفس المبلغ، ربطة 50 صحناً => سعر الصحن يتضاعف.
      final c = UnitCostCalculator.cartonPurchaseCosts(
        amount: 500,
        bundles: 5,
        traysPerBundle: 50,
      );

      expect(c.perBundle, 100.0);
      expect(c.perTray, 2.0); // 100 ÷ 50 لا 100 ÷ 100
      expect(c.perCarton, closeTo(24.0, 1e-9));
    });

    test('صفر ربطات أو traysPerBundle صفري => أصفار بلا قسمة', () {
      expect(
        UnitCostCalculator.cartonPurchaseCosts(amount: 500, bundles: 0).isUsable,
        isFalse,
      );
      expect(
        UnitCostCalculator.cartonPurchaseCosts(
          amount: 500,
          bundles: 5,
          traysPerBundle: 0,
        ).isUsable,
        isFalse,
      );
    });

    test('مبلغ صفري => كلفة غير قابلة للاستخدام لا صفر مضلّل', () {
      final c = UnitCostCalculator.cartonPurchaseCosts(amount: 0, bundles: 5);
      expect(c.isUsable, isFalse);
      expect(c.perEgg, 0.0);
    });

    test('eggsPerTray = 0 يمنع القسمة على صفر', () {
      final c = UnitCostCalculator.cartonPurchaseCosts(
        amount: 500,
        bundles: 5,
        eggsPerTray: 0,
      );
      expect(c.perEgg, 0.0);
      expect(c.isUsable, isFalse); // perEgg صفري => الفاتورة غير صالحة
    });
  });

  group('feedBagCost — كلفة الكيس من سعر الكيلو', () {
    test('50 كغ/كيس افتراضياً', () {
      expect(UnitCostCalculator.feedBagCost(pricePerKg: 0.4), closeTo(20.0, 1e-9));
    });

    test('وزن كيس مخصّص للمزرعة', () {
      expect(
        UnitCostCalculator.feedBagCost(pricePerKg: 0.4, kgPerBag: 25),
        closeTo(10.0, 1e-9),
      );
    });

    test('سعر غائب أو غير صالح => null لا صفر', () {
      expect(UnitCostCalculator.feedBagCost(pricePerKg: null), isNull);
      expect(UnitCostCalculator.feedBagCost(pricePerKg: 0), isNull);
      expect(UnitCostCalculator.feedBagCost(pricePerKg: -1), isNull);
    });

    test('وزن كيس صفري => null (لا توزيع على صفر)', () {
      expect(
        UnitCostCalculator.feedBagCost(pricePerKg: 0.4, kgPerBag: 0),
        isNull,
      );
    });
  });

  group('sumExpenses — عدّاد ما لم يُسعّر', () {
    ExpenseModel expense(double amount) => ExpenseModel(
          farmId: 'farm-1',
          date: DateTime(2026, 12, 1),
          category: ExpenseCategory.feed,
          amount: amount,
        );

    test('يجمع الصالح فقط ويعدّ الباقي', () {
      final r = UnitCostCalculator.sumExpenses([
        expense(100),
        expense(50),
        expense(0), // بلا سعر
        expense(-25), // تصحيح اتجاه آخر، لا يُجمع
      ]);

      expect(r.total, 150.0);
      expect(r.unpricedCount, 2);
      expect(r.hasUnpriced, isTrue);
    });

    test('قائمة فارغة => صفر بلا تحذير', () {
      final r = UnitCostCalculator.sumExpenses([]);
      expect(r.total, 0.0);
      expect(r.unpricedCount, 0);
      expect(r.hasUnpriced, isFalse);
    });

    test('اللانهاية تُعدّ غير مسعّرة لا تُفسد المجموع', () {
      final r = UnitCostCalculator.sumExpenses([
        expense(100),
        expense(double.infinity),
      ]);
      expect(r.total, 100.0);
      expect(r.unpricedCount, 1);
    });
  });

  group('sumFeedReceived — شحنة بلا سعر لا تُسقط بصمت', () {
    FeedReceivedModel received({
      required double quantityKg,
      double? pricePerKg,
    }) =>
        FeedReceivedModel(
          farmId: 'farm-1',
          date: DateTime(2026, 12, 1),
          entryMode: FeedEntryMode.kg,
          quantity: quantityKg,
          quantityKg: quantityKg,
          feedType: FeedType.starter,
          pricePerKg: pricePerKg,
        );

    test('الكمية × سعر الكيلو', () {
      final r = UnitCostCalculator.sumFeedReceived([
        received(quantityKg: 100, pricePerKg: 0.5),
        received(quantityKg: 50, pricePerKg: 0.4),
      ]);

      expect(r.total, closeTo(70.0, 1e-9)); // 50 + 20
      expect(r.unpricedCount, 0);
    });

    test('بلا سعر => خارج المجموع وداخل العدّاد', () {
      final r = UnitCostCalculator.sumFeedReceived([
        received(quantityKg: 100, pricePerKg: 0.5),
        received(quantityKg: 80), // لم يُسعَّر بعد
      ]);

      expect(r.total, closeTo(50.0, 1e-9));
      expect(r.unpricedCount, 1);
      expect(r.hasUnpriced, isTrue);
    });

    test('كمية صفرية مع سعر => غير مسعّرة', () {
      final r = UnitCostCalculator.sumFeedReceived([
        received(quantityKg: 0, pricePerKg: 0.5),
      ]);
      expect(r.total, 0.0);
      expect(r.unpricedCount, 1);
    });
  });

  group('eggEconomics — كلفة البيضة والهامش', () {
    test('حساب عادي: كلفة وهامش موجب', () {
      final e = UnitCostCalculator.eggEconomics(
        totalCost: 100,
        revenue: 200,
        totalEggs: 100,
      );

      expect(e.costPerEgg, closeTo(1.0, 1e-9));
      expect(e.marginPerEgg, closeTo(1.0, 1e-9));
      expect(e.marginTotal, closeTo(100.0, 1e-9));
      expect(e.hasData, isTrue);
      expect(e.isLoss, isFalse);
      expect(e.costIsUnderstated, isFalse);
    });

    test('صفر بيض => لا بيانات، لا قسمة على صفر', () {
      final e = UnitCostCalculator.eggEconomics(
        totalCost: 100,
        revenue: 200,
        totalEggs: 0,
      );

      expect(e.hasData, isFalse);
      // isLoss تتطلب hasData، فلا يُعلَن خسارة بلا بيانات.
      expect(e.isLoss, isFalse);
      expect(e.costPerEgg, 0.0);
    });

    test('هامش سالب => خسارة تُعلَن ولا تُصفَّر', () {
      final e = UnitCostCalculator.eggEconomics(
        totalCost: 300,
        revenue: 200,
        totalEggs: 100,
      );

      expect(e.marginPerEgg, closeTo(-1.0, 1e-9));
      expect(e.marginTotal, closeTo(-100.0, 1e-9));
      expect(e.isLoss, isTrue);
    });

    test('بنود بلا سعر تُعلَن كتكلفة ناقصة', () {
      final e = UnitCostCalculator.eggEconomics(
        totalCost: 100,
        revenue: 200,
        totalEggs: 100,
        unpricedCostItems: 3,
      );

      expect(e.costIsUnderstated, isTrue);
      expect(e.unpricedCostItems, 3);
    });

    test('مدخلات سالبة تُطبَّع إلى صفر لا إلى تكلفة سالبة', () {
      final e = UnitCostCalculator.eggEconomics(
        totalCost: -50,
        revenue: 100,
        totalEggs: -10,
        unpricedCostItems: -2,
      );

      expect(e.totalCost, 0.0);
      expect(e.totalEggs, 0);
      expect(e.unpricedCostItems, 0);
      expect(e.hasData, isFalse);
    });
  });
}
