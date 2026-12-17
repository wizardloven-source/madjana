import '../constants/app_constants.dart';
import '../models/expense_model.dart';
import '../models/feed_received_model.dart';
import '../utils/farm_analytics.dart';

/// إجمالي مصروفات/استلامات مع عدّاد ما لم يُسعّر.
///
/// الفصل بين `total` و`unpricedCount` مقصود: الكمية بلا سعر ليست تكلفة
/// (docs/ACCOUNTING_RULES.md §5)، لكن إسقاطها بصمت يجعل كلفة البيضة تبدو
/// أقلّ من الحقيقة فيُقرأ الهامش على أنه ربح أكبر. العدّاد يجعل النقص مرئياً.
class UnpricedTotal {
  /// مجموع ما سُعِّر فعلاً.
  final double total;

  /// عدد البنود التي أُسقطت لأنها بلا سعر.
  final int unpricedCount;

  const UnpricedTotal({required this.total, required this.unpricedCount});

  static const UnpricedTotal empty = UnpricedTotal(total: 0, unpricedCount: 0);

  bool get hasUnpriced => unpricedCount > 0;
}

/// كلفة البيضة الواحدة وهامشها لفترة محددة.
///
/// كل الحقول المالية معرّفة دائماً (صفر عند غياب الأساس) فلا تحتاج فحص null،
/// و[hasData] وحدها تخبر إن كان الرقم ذا معنى.
class EggEconomics {
  /// التكلفة الكلية للفترة (علف + أدوية + مصاريف …).
  final double totalCost;

  /// الإيراد الكلي للفترة.
  final double revenue;

  /// عدد البيض المنتج في الفترة — مقام كل المعدّلات.
  final int totalEggs;

  /// التكلفة ÷ عدد البيض.
  final double costPerEgg;

  /// (الإيراد − التكلفة) ÷ عدد البيض. سالب = خسارة، ولا يُصفَّر.
  final double marginPerEgg;

  /// الإيراد − التكلفة.
  final double marginTotal;

  /// بنود أُسقطت من [totalCost] لأنها بلا سعر — تنبيه لا خطأ.
  final int unpricedCostItems;

  const EggEconomics({
    required this.totalCost,
    required this.revenue,
    required this.totalEggs,
    required this.costPerEgg,
    required this.marginPerEgg,
    required this.marginTotal,
    required this.unpricedCostItems,
  });

  /// لا معنى لأي معدّل بلا بيض: الشاشة تعرض «لا بيانات» بدل صفر مضلّل.
  bool get hasData => totalEggs > 0;

  /// خسارة فعلية — تُعرض بلون تحذير لا كرقم عادي.
  bool get isLoss => hasData && marginPerEgg < 0;

  /// هل الرقم مبني على تكلفة ناقصة (بنود بلا سعر)؟
  bool get costIsUnderstated => unpricedCostItems > 0;
}

/// كلفة وحدة مشتقات من فاتورة ربطات صحون الكرتون.
///
/// عند شراء صحون فارغة يدفع المدير مبلغاً مقابل [bundles] ربطة، والربطة
/// [traysPerBundle] صحناً (100 افتراضاً، وقابل للتجاوز لكل مزرعة). من هنا
/// تُشتق ثلاثة أسعار كان على المدير حسابها يدوياً: سعر الصحن، وسعر الكرتون
/// (12 صحناً)، وسعر البيضة الواحدة عند تعبئتها.
class CartonPurchaseCosts {
  /// سعر الربطة الواحدة.
  final double perBundle;

  /// سعر الصحن الواحد — الرقم الذي يستعمله المخزون فعلاً.
  final double perTray;

  /// سعر الكرتون الكامل (بصحونه).
  final double perCarton;

  /// نصيب البيضة الواحدة من كلفة الصحن = سعر الصحن ÷ 30.
  ///
  /// ليست الكلفة الكلية للبيضة (العلف والأدوية يضافان في [EggEconomics])،
  /// بل حصة العبوة وحدها — وهذا هو الرقم المفقود الذي يدفع المدير إلى
  /// تقدير الكلفة بالحدس.
  final double perEgg;

  const CartonPurchaseCosts({
    required this.perBundle,
    required this.perTray,
    required this.perCarton,
    required this.perEgg,
  });

  static const CartonPurchaseCosts zero = CartonPurchaseCosts(
    perBundle: 0,
    perTray: 0,
    perCarton: 0,
    perEgg: 0,
  );

  /// فاتورة بلا مبلغ أو بلا كمية لا تُنتج سعراً.
  bool get isUsable =>
      perBundle > 0 && perTray > 0 && perCarton > 0 && perEgg > 0;
}

/// اشتقاق كلفة الوحدة من سعر الشراء، ثم كلفة البيضة وهامشها.
///
/// **لماذا هذا الملف موجود:** المنتج يعرف كم أنفق (المصاريف) وكم أنتج
/// (البيض)، لكنه لا يعرف كلفة البيضة الواحدة ولا هامشها — وهو أكبر نقص
/// وظيفي في التطبيق (تقرير التدقيق §6.3). المدير يقرّر «هل أبيع الكرتون
/// بـ X؟» بلا رقم كلفة، فيبقى القرار حدسياً.
///
/// **ما لا يفعله عمداً:**
/// - لا يعيد كتابة صيغ [FarmAnalytics]. `costPerEgg` و`marginPerEgg` هناك
///   هي المرجع الوحيد للقسمة على عدد البيض، وهذا الملف يستدعيها ويغلّفها
///   بتفصيل للعرض فقط (إيراد، صافٍ، عدّاد غير المسعّر).
/// - لا يعدّل [FlockCostCalculator]. تكلفة القطيع تبقى كما هي بالضبط، وهذا
///   ملف قراءة/عرض لا يغيّر أي رقم محاسبي قائم.
/// - لا يستورد Flutter (حزمة `core` نقية، sdk >= 3.0.0).
class UnitCostCalculator {
  const UnitCostCalculator._();

  /// سعر الوحدة = المبلغ ÷ عدد الوحدات.
  ///
  /// يعيد `null` بدل صفر أو قسمة غير معرّفة عندما يكون أي طرف غير صالح:
  /// «لا أعرف» تختلف عن «صفر»، وخلطهما يجعل تقرير الكلفة يكذب بصمت.
  static double? pricePerUnit({required double amount, required double units}) {
    if (!amount.isFinite || !units.isFinite) return null;
    if (amount <= 0 || units <= 0) return null;
    return amount / units;
  }

  /// كلفة صحن/كرتون/بيضة من فاتورة شراء ربطات الكرتون.
  ///
  /// [traysPerBundle] يُمرَّر من إعدادات المزرعة (`farms.trays_per_bundle`)
  /// لا من ثابت مكتوب، لأن المزارع تختلف في حجم الربطة — وهو نفس سبب
  /// إصلاح بند «traysPerBundle» في المرحلة الثالثة.
  static CartonPurchaseCosts cartonPurchaseCosts({
    required double amount,
    required int bundles,
    int traysPerBundle = AppConstants.traysPerBundle,
    int traysPerCarton = AppConstants.traysPerCarton,
    int eggsPerTray = AppConstants.eggsPerTray,
  }) {
    if (bundles <= 0 || traysPerBundle <= 0) return CartonPurchaseCosts.zero;

    final perBundle = pricePerUnit(
      amount: amount,
      units: bundles.toDouble(),
    );
    if (perBundle == null) return CartonPurchaseCosts.zero;

    final perTray = perBundle / traysPerBundle;
    final perCarton = perTray * traysPerCarton;
    final perEgg = eggsPerTray > 0 ? perTray / eggsPerTray : 0.0;

    return CartonPurchaseCosts(
      perBundle: perBundle,
      perTray: perTray,
      perCarton: perCarton,
      perEgg: perEgg,
    );
  }

  /// كلفة كيس العلف من سعر الكيلوغرام.
  ///
  /// الكيس لا يُسعَّر في الفاتورة (السعر بالكيلو)، لكن العامل يفكّر
  /// بالأكياس. التحويل هنا يعيد نفس منطق [EggCalculator.kgToBags] معكوساً
  /// بدل تكرار الرقم 50.
  static double? feedBagCost({
    double? pricePerKg,
    double kgPerBag = AppConstants.kgPerBag,
  }) {
    if (pricePerKg == null || !pricePerKg.isFinite || pricePerKg <= 0) {
      return null;
    }
    if (kgPerBag <= 0) return null;
    return pricePerKg * kgPerBag;
  }

  /// مجموع المصاريف، مع عدّ تصنيف «شراء صحون» لاستخراج سعره لاحقاً.
  ///
  /// المصروف ذو المبلغ الصفري أو السالب يُعدّ بلا سعر: مبلغ سالب في مصروف
  /// يعني تصحيحاً في اتجاه آخر، وجمعه هنا يقلّل التكلفة الكلية بصمت.
  static UnpricedTotal sumExpenses(Iterable<ExpenseModel> expenses) {
    var total = 0.0;
    var unpriced = 0;
    for (final e in expenses) {
      if (!e.amount.isFinite || e.amount <= 0) {
        unpriced++;
        continue;
      }
      total += e.amount;
    }
    return UnpricedTotal(total: total, unpricedCount: unpriced);
  }

  /// مجموع قيمة استلامات العلف = الكمية × سعر الكيلو.
  ///
  /// شحنة بلا `pricePerKg` تدخل في [UnpricedTotal.unpricedCount] ولا في
  /// المجموع — نفس معالجة [FlockCostCalculator] حتى لا يختلف رقمان لنفس
  /// الشحنة بين شاشة وأخرى.
  static UnpricedTotal sumFeedReceived(Iterable<FeedReceivedModel> received) {
    var total = 0.0;
    var unpriced = 0;
    for (final r in received) {
      final price = r.pricePerKg;
      if (price == null || !price.isFinite || price <= 0) {
        unpriced++;
        continue;
      }
      if (!r.quantityKg.isFinite || r.quantityKg <= 0) {
        unpriced++;
        continue;
      }
      total += r.quantityKg * price;
    }
    return UnpricedTotal(total: total, unpricedCount: unpriced);
  }

  /// كلفة البيضة والهامش من أرقام الفترة.
  ///
  /// الصيغتان تُؤخذان حرفياً من [FarmAnalytics] (`costPerEgg`،
  /// `marginPerEgg`) بلا إعادة كتابة، حتى لا ينشأ تعريف ثانٍ لكلفة البيضة
  /// يختلف عن التحليلات والتقارير.
  static EggEconomics eggEconomics({
    required double totalCost,
    required double revenue,
    required int totalEggs,
    int unpricedCostItems = 0,
  }) {
    final safeCost = totalCost.isFinite && totalCost > 0 ? totalCost : 0.0;
    final safeRevenue = revenue.isFinite ? revenue : 0.0;

    return EggEconomics(
      totalCost: safeCost,
      revenue: safeRevenue,
      totalEggs: totalEggs < 0 ? 0 : totalEggs,
      costPerEgg: FarmAnalytics.costPerEgg(
        totalCost: safeCost,
        totalEggs: totalEggs,
      ),
      marginPerEgg: FarmAnalytics.marginPerEgg(
        revenue: safeRevenue,
        totalCost: safeCost,
        totalEggs: totalEggs,
      ),
      marginTotal: safeRevenue - safeCost,
      unpricedCostItems: unpricedCostItems < 0 ? 0 : unpricedCostItems,
    );
  }
}
