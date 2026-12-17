library core;

// الخطأ
export 'src/errors/sync_failure.dart';
export 'src/errors/operation_failure.dart';
export 'src/errors/arabic_error_message.dart';

// الثوابت
export 'src/constants/app_constants.dart';
export 'src/constants/enums.dart';

// النماذج
export 'src/models/user_model.dart';
export 'src/models/farm_model.dart';
export 'src/models/flock_model.dart';
export 'src/models/egg_production_model.dart';
export 'src/models/mortality_model.dart';
export 'src/models/feed_consumption_model.dart';
export 'src/models/feed_received_model.dart';
export 'src/models/dispatch_model.dart';
export 'src/models/dispatch_request_model.dart';
export 'src/models/customer_model.dart';
export 'src/models/payment_model.dart';
export 'src/models/medicine_model.dart';
export 'src/models/medication_model.dart';
export 'src/models/expense_model.dart';
export 'src/models/revenue_model.dart';
export 'src/models/inventory_model.dart';
export 'src/models/notification_models.dart';
export 'src/models/opening_balance_model.dart';
export 'src/models/sync_change_model.dart';
export 'src/models/sync_health_entry.dart';
export 'src/models/batch_upload_result.dart';
export 'src/models/conflict_model.dart';
export 'src/models/pro_features_models.dart';
export 'src/models/partner_model.dart';
export 'src/models/profit_distribution.dart';
export 'src/models/profit_distribution_preview.dart';
export 'src/models/partner_withdrawal.dart';
export 'src/models/partner_summary.dart';

// الأدوات
export 'src/utils/egg_calculator.dart';
export 'src/utils/formatters.dart';
export 'src/utils/farm_analytics.dart';
export 'src/services/phase1_analytics.dart';
export 'src/services/flock_cost_calculator.dart';
export 'src/services/unit_cost_calculator.dart';
export 'src/services/opening_balance_audit.dart';

// واجهات المستودعات
export 'src/repositories/auth_repository.dart';
export 'src/repositories/egg_production_repository.dart';
export 'src/repositories/mortality_repository.dart';
export 'src/repositories/feed_repository.dart';
export 'src/repositories/dispatch_repository.dart';
export 'src/repositories/notification_repository.dart';
export 'src/repositories/medication_repository.dart';
export 'src/repositories/payment_repository.dart';
export 'src/repositories/sync_repository.dart';
export 'src/repositories/admin_repositories.dart';
export 'src/repositories/ops_repositories.dart';
export 'src/repositories/opening_balance_repository.dart';
export 'src/repositories/conflict_repository.dart';
export 'src/repositories/partner_repository.dart';
export 'src/repositories/partnership_repository.dart';
export 'src/repositories/partner_withdrawal_repository.dart';

// حالات الاستخدام
export 'src/usecases/save_egg_production_usecase.dart';
export 'src/usecases/save_mortality_usecase.dart';
export 'src/usecases/save_feed_consumption_usecase.dart';
export 'src/usecases/save_dispatch_usecase.dart';
export 'src/usecases/save_medication_usecase.dart';
export 'src/usecases/sync_data_usecase.dart';
export 'src/usecases/conflict_usecases.dart';

export 'src/constants/splash_tips.dart';
export 'src/constants/sync_contract.dart';
