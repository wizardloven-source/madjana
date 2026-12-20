import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:sqflite/sqflite.dart';
import 'package:path/path.dart';

/// قاعدة البيانات المحلية - Offline-first
///
/// تحتوي على:
/// 1. جداول البيانات التشغيلية (نسخة محلية)
/// 2. طابور المزامنة (sync_queue)
/// 3. جدول الجلسة (session)
class LocalDatabase {
  static Database? _database;
  static const String _dbName = 'poultry_farm.db';
  static const int _dbVersion = 35;

  /// مسار ثابت لم يتغير حسب دليل العمل (يُعيّن على منصة سطح المكتب
  /// في main() ليكون موقعاً موحّداً على مستوى المستخدم)
  static String? _overridePath;

  /// تعيين مسار ثابت لقاعدة البيانات (لمنصات لا تُعتمد فيها
  /// getDatabasesPath على CWD، كـ Windows).
  static void setDatabasePath(String path) {
    _overridePath = path;
  }

  /// الحصول على نسخة قاعدة البيانات
  static Future<Database> get database async {
    _database ??= await _initDatabase();
    return _database!;
  }

  /// ═══ PHASE 2: إعادة تعيين القاعدة المفتوحة (بعد الاستعادة الاحتياطية) ═══
  /// تُغلق القاعدة الحالية وتُعيد تهيئتها من قرص في المرة القادمة.
  /// ⚠️ يجب استخدامها فقط بعد عمل نسخة أمان أو ضمن عملية استعادة
  /// وليست آمنة أثناء وجود عمليات كتابة نشطة.
  static Future<void> reset() async {
    if (_database != null) {
      await _database!.close();
      _database = null;
    }
  }

  /// مسار ملف قاعدة البيانات (للنسخ الاحتياطي)
  static Future<String> databasePath() async {
    if (_overridePath != null) return _overridePath!;
    final dbPath = await getDatabasesPath();
    return join(dbPath, _dbName);
  }

  /// اسم ملف القاعدة
  static String get dbName => _dbName;

  /// تهيئة قاعدة البيانات
  static Future<Database> _initDatabase() async {
    if (_overridePath != null) {
      final overrideDir = Directory(_overridePath!).parent.path;
      await Directory(overrideDir).create(recursive: true);
      return await openDatabase(
        _overridePath!,
        version: _dbVersion,
        onCreate: _onCreate,
        onUpgrade: _onUpgrade,
      );
    }
    final dbPath = await getDatabasesPath();
    final path = join(dbPath, _dbName);

    return await openDatabase(
      path,
      version: _dbVersion,
      onCreate: _onCreate,
      onUpgrade: _onUpgrade,
    );
  }

  static String? _cachedDeviceId;

  /// معرّف الجهاز — يُولَّد مرة واحدة ويُخزَّن في app_settings.
  /// يُستخدم في طابور المزامنة لتتبّع مصدر كل تغيير.
  static Future<String> getDeviceId() async {
    if (_cachedDeviceId != null) return _cachedDeviceId!;
    final db = await database;
    final rows = await db.query(
      'app_settings',
      where: 'key = ?',
      whereArgs: ['device_id'],
      limit: 1,
    );
    if (rows.isNotEmpty) {
      final existing = rows.first['value'] as String?;
      if (existing != null && existing.isNotEmpty) {
        _cachedDeviceId = existing;
        return existing;
      }
    }
    final newId = _generateUuidV4();
    await db.insert(
      'app_settings',
      {'key': 'device_id', 'value': newId},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    _cachedDeviceId = newId;
    return newId;
  }

  /// توليد UUID v4 عشوائي آمن
  static String _generateUuidV4() {
    final rng = Random.secure();
    final bytes = List<int>.generate(16, (_) => rng.nextInt(256));
    bytes[6] = (bytes[6] & 0x0F) | 0x40;
    bytes[8] = (bytes[8] & 0x3F) | 0x80;
    final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
        '${hex.substring(12, 16)}-${hex.substring(16, 20)}-'
        '${hex.substring(20)}';
  }

  /// إنشاء الجداول
  static Future<void> _onCreate(Database db, int version) async {
    await db.execute('''
      CREATE TABLE egg_production (
        id TEXT PRIMARY KEY,
        farm_id TEXT NOT NULL,
        flock_id TEXT NOT NULL,
        date TEXT NOT NULL,
        cartons INTEGER NOT NULL DEFAULT 0,
        trays INTEGER NOT NULL DEFAULT 0,
        loose_eggs INTEGER NOT NULL DEFAULT 0,
        total_eggs INTEGER NOT NULL DEFAULT 0,
        broken_eggs INTEGER DEFAULT 0,
        dirty_eggs INTEGER DEFAULT 0,
        tray_weight_kg REAL,
        section_no INTEGER,
        worker_id TEXT NOT NULL,
        sync_status TEXT DEFAULT 'pending',
        version INTEGER DEFAULT 1,
        deleted_at TEXT,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL,
        review_status TEXT DEFAULT 'pending',
        review_note TEXT,
        reviewed_at TEXT,
        reviewed_by TEXT,
        pending_image_path TEXT
      )
    ''');

    await db.execute('''
      CREATE TABLE mortality (
        id TEXT PRIMARY KEY,
        farm_id TEXT NOT NULL,
        flock_id TEXT NOT NULL,
        date TEXT NOT NULL,
        count INTEGER NOT NULL,
        reason TEXT NOT NULL,
        reason_other TEXT,
        notes TEXT,
        image_url TEXT,
        worker_id TEXT NOT NULL,
        section_no INTEGER,
        sync_status TEXT DEFAULT 'pending',
        version INTEGER DEFAULT 1,
        deleted_at TEXT,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL,
        review_status TEXT DEFAULT 'pending',
        review_note TEXT,
        reviewed_at TEXT,
        reviewed_by TEXT,
        -- ═══ PHASE 4 ═══
        -- كان هذا العمود يُضاف في ترقية v35 فقط. القاعدة الجديدة تُنشأ مباشرة
        -- بالإصدار 35 فلا تمرّ بالترقية، فيبقى الجدول بلا عمود، ويفشل
        -- setPendingImagePath وgetPendingImageUploads على أي تثبيت جديد —
        -- أي أن مسار «إعادة محاولة رفع الصور» لم يكن يعمل إلا لمن رقّى
        -- من إصدار أقدم. العمود محلي بالكامل ولا يُرسل في المزامنة الصاعدة.
        pending_image_path TEXT
      )
    ''');

    await db.execute('''
      CREATE TABLE feed_consumption (
        id TEXT PRIMARY KEY,
        farm_id TEXT NOT NULL,
        flock_id TEXT,
        date TEXT NOT NULL,
        entry_mode TEXT NOT NULL,
        bags_count INTEGER DEFAULT 0,
        quantity_kg REAL NOT NULL,
        worker_id TEXT NOT NULL,
        section_no INTEGER,
        sync_status TEXT DEFAULT 'pending',
        version INTEGER DEFAULT 1,
        deleted_at TEXT,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL,
        review_status TEXT DEFAULT 'pending',
        review_note TEXT,
        reviewed_at TEXT,
        reviewed_by TEXT
      )
    ''');

    await db.execute('''
      CREATE TABLE egg_dispatch (
        id TEXT PRIMARY KEY,
        farm_id TEXT NOT NULL,
        flock_id TEXT,
        date TEXT NOT NULL,
        customer_id TEXT NOT NULL,
        cartons INTEGER NOT NULL DEFAULT 0,
        trays INTEGER NOT NULL DEFAULT 0,
        total_eggs INTEGER NOT NULL DEFAULT 0,
        tray_weight_kg REAL,
        notes TEXT,
        payment_status TEXT DEFAULT 'unpaid',
        worker_id TEXT NOT NULL,
        sync_status TEXT DEFAULT 'pending',
        version INTEGER DEFAULT 1,
        deleted_at TEXT,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE feed_received (
        id TEXT PRIMARY KEY,
        farm_id TEXT NOT NULL,
        flock_id TEXT,
        date TEXT NOT NULL,
        entry_mode TEXT NOT NULL,
        quantity REAL NOT NULL,
        quantity_kg REAL NOT NULL,
        feed_type TEXT NOT NULL,
        supplier TEXT,
        invoice_number TEXT,
        price_per_kg REAL,
        notes TEXT,
        worker_id TEXT NOT NULL,
        section_no INTEGER,
        sync_status TEXT DEFAULT 'pending',
        version INTEGER DEFAULT 1,
        deleted_at TEXT,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE medications (
        id TEXT PRIMARY KEY,
        farm_id TEXT NOT NULL,
        flock_id TEXT,
        date TEXT NOT NULL,
        type TEXT NOT NULL,
        medicine_name TEXT NOT NULL,
        dosage TEXT NOT NULL,
        administration_route TEXT NOT NULL,
        treatment_days INTEGER,
        withdrawal_days INTEGER DEFAULT 0,
        notes TEXT,
        worker_id TEXT NOT NULL,
        sync_status TEXT DEFAULT 'pending',
        version INTEGER DEFAULT 1,
        deleted_at TEXT,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE customers (
        id TEXT PRIMARY KEY,
        farm_id TEXT NOT NULL,
        name TEXT NOT NULL,
        phone TEXT NOT NULL,
        notes TEXT,
        total_debt REAL DEFAULT 0,
        is_global INTEGER DEFAULT 0,
        sync_status TEXT DEFAULT 'synced',
        version INTEGER DEFAULT 1,
        deleted_at TEXT,
        created_at TEXT NOT NULL,
        updated_at TEXT
      )
    ''');

    await db.execute('''
      CREATE TABLE medicines_catalog (
        id TEXT PRIMARY KEY,
        name TEXT NOT NULL,
        type TEXT NOT NULL,
        withdrawal_days INTEGER DEFAULT 0
      )
    ''');

    await db.execute('''
      CREATE TABLE flocks (
        id TEXT PRIMARY KEY,
        farm_id TEXT NOT NULL,
        breed TEXT NOT NULL,
        start_date TEXT NOT NULL,
        initial_count INTEGER NOT NULL,
        current_count INTEGER NOT NULL,
        status TEXT DEFAULT 'active',
        sections_count INTEGER DEFAULT 1,
        version INTEGER DEFAULT 1,
        deleted_at TEXT
      )
    ''');

    // كاش المستخدمين (يُملأ من السحابة عند المزامنة) - لشاشة المستخدمين بدون إنترنت
    await db.execute('''
      CREATE TABLE users (
        id TEXT PRIMARY KEY,
        farm_id TEXT NOT NULL,
        name TEXT NOT NULL,
        phone TEXT NOT NULL,
        role TEXT NOT NULL DEFAULT 'worker',
        is_active INTEGER NOT NULL DEFAULT 1,
        created_at TEXT NOT NULL
      )
    ''');

    // جدول المدفوعات/القبض (للمدير فقط)
    await db.execute('''
      CREATE TABLE payments (
        id TEXT PRIMARY KEY,
        farm_id TEXT NOT NULL,
        dispatch_id TEXT,
        customer_id TEXT NOT NULL,
        date TEXT NOT NULL,
        price_per_carton REAL NOT NULL DEFAULT 0,
        total_due REAL NOT NULL DEFAULT 0,
        amount_paid REAL NOT NULL DEFAULT 0,
        payment_method TEXT NOT NULL DEFAULT 'cash',
        currency TEXT DEFAULT 'dollar',
        exchange_rate REAL,
        due_date TEXT,
        notes TEXT,
        manager_id TEXT NOT NULL,
        created_at TEXT NOT NULL,
        sync_status TEXT DEFAULT 'synced',
        version INTEGER DEFAULT 1,
        deleted_at TEXT,
        updated_at TEXT
      )
    ''');

    // جدول المصروفات (للمدير فقط)
    await db.execute('''
      CREATE TABLE expenses (
        id TEXT PRIMARY KEY,
        farm_id TEXT NOT NULL,
        date TEXT NOT NULL,
        category TEXT NOT NULL,
        description TEXT,
        amount REAL NOT NULL DEFAULT 0,
        currency TEXT DEFAULT 'dollar',
        exchange_rate REAL,
        carton_bundles INTEGER,
        sync_status TEXT DEFAULT 'synced',
        version INTEGER DEFAULT 1,
        deleted_at TEXT,
        created_at TEXT,
        updated_at TEXT
      )
    ''');

    // جدول عناصر المخزون (للمدير فقط)
    await db.execute('''
CREATE TABLE inventory_items (
  id TEXT PRIMARY KEY,
  farm_id TEXT NOT NULL,
  name TEXT NOT NULL,
  unit TEXT NOT NULL DEFAULT 'piece',
  quantity REAL NOT NULL DEFAULT 0,
  low_stock_threshold REAL NOT NULL DEFAULT 5,
  notes TEXT,
  flock_id TEXT,
  system_key TEXT,
  version INTEGER DEFAULT 1,
  updated_at TEXT
  )
  ''');

    // جدول حركات المخزون (للمدير فقط)
    await db.execute('''
      CREATE TABLE inventory_transactions (
        id TEXT PRIMARY KEY,
        item_id TEXT NOT NULL,
        date TEXT NOT NULL,
        type TEXT NOT NULL,
        quantity REAL NOT NULL,
        note TEXT,
        user_id TEXT
      )
    ''');

    // جدول تسويات رصيد المخزون (تعديل يدوي للمدير - مزامن مع الخادم)
    await db.execute('''
      CREATE TABLE stock_adjustments (
        id TEXT PRIMARY KEY,
        farm_id TEXT NOT NULL,
        stock_type TEXT NOT NULL,
        delta_qty REAL NOT NULL,
        reason TEXT,
        notes TEXT,
        date TEXT NOT NULL,
        manager_id TEXT NOT NULL,
        sync_status TEXT DEFAULT 'synced',
        version INTEGER DEFAULT 1,
        deleted_at TEXT,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL
      )
    ''');

    // v26: جدول تسويات المخزون (تعديل رصيد يدوي) - يُزامن كباقي الجداول
    await db.execute('''
      CREATE TABLE IF NOT EXISTS stock_adjustments (
        id TEXT PRIMARY KEY,
        farm_id TEXT NOT NULL,
        stock_type TEXT NOT NULL CHECK (stock_type IN ('eggs', 'cartons', 'feed')),
        delta_qty REAL NOT NULL,
        reason TEXT,
        notes TEXT,
        date TEXT NOT NULL,
        manager_id TEXT NOT NULL,
        sync_status TEXT DEFAULT 'synced',
        version INTEGER DEFAULT 1,
        deleted_at TEXT,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL
      )
    ''');

    // جدول إعدادات التطبيق (مفتاح/قيمة)
    await db.execute('''
      CREATE TABLE app_settings (
        key TEXT PRIMARY KEY,
        value TEXT
      )
    ''');

    // جدول طابور المزامنة
    await db.execute('''
      CREATE TABLE sync_queue (
        id TEXT PRIMARY KEY,
        operation_id TEXT,
        farm_id TEXT,
        table_name TEXT NOT NULL,
        record_id TEXT NOT NULL,
        action TEXT NOT NULL,
        payload TEXT NOT NULL,
        user_id TEXT NOT NULL,
        attempts INTEGER DEFAULT 0,
        last_error TEXT,
        last_error_code TEXT,
        next_retry_at TEXT,
        status TEXT DEFAULT 'pending',
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL
      )
    ''');

    // حالة آخر مصالحة حذف لكل مزرعة.
    // منفصلة عن sync_state عمداً: sync_state هو watermark السحب، وكتب
    // حالة المصالحة فيه كان يصفّر last_pulled_version في الدورة التالية.
    await db.execute('''
      CREATE TABLE IF NOT EXISTS sync_reconcile_state (
        farm_id TEXT PRIMARY KEY,
        updated_at TEXT NOT NULL
      )
    ''');

    // سجل عمليات المزامنة (مركز المزامنة - يعرض تاريخ كل مزامنة فعلية)
    await db.execute('''
      CREATE TABLE sync_history (
        id TEXT PRIMARY KEY,
        created_at TEXT NOT NULL,
        uploaded INTEGER DEFAULT 0,
        downloaded INTEGER DEFAULT 0,
        failed INTEGER DEFAULT 0,
        errored_tables TEXT,
        error_message TEXT
      )
    ''');

    // تتبع آخر إصدار مُستلم من الخادم (للسحب التزايدي)
    await db.execute('''
      CREATE TABLE sync_state (
        id TEXT PRIMARY KEY DEFAULT 'local',
        last_pulled_version INTEGER DEFAULT 0,
        updated_at TEXT NOT NULL
      )
    ''');

    // v30: سجل إصدار المخطط المحلي — يُقارن مع current_schema_version()
    // (إصدار الخادم) قبل المزامنة. يُسجَّل عند الإنشاء والترقية من v29.
    await db.execute('''
      CREATE TABLE local_schema_meta (
        key TEXT PRIMARY KEY,
        value TEXT
      )
    ''');
    await db.insert('local_schema_meta', {
      'key': 'schema_version',
      'value': '$_dbVersion',
    });

    // جدول الجلسة
    await db.execute('''
      CREATE TABLE session (
        id INTEGER PRIMARY KEY CHECK (id = 1),
        user_id TEXT,
        farm_id TEXT,
        remember_token TEXT,
        last_login TEXT,
        user_json TEXT
      )
    ''');

    // ملاحظات العامل الشخصية (نصية/صوتية - تبقى على الهاتف فقط)
    await db.execute('''
      CREATE TABLE worker_notes (
        id TEXT PRIMARY KEY,
        content TEXT,
        audio_path TEXT,
        created_at TEXT NOT NULL
      )
    ''');

    // تذكيرات العامل الخاصة (تبقى على الهاتف فقط)
    await db.execute('''
      CREATE TABLE worker_reminders (
        id TEXT PRIMARY KEY,
        title TEXT NOT NULL,
        body TEXT,
        created_at TEXT NOT NULL
      )
    ''');

    // تنبيهات الطوارئ غير المُرسَلة (محلية — تُحفظ حتى يعود الاتصال)
    await db.execute('''
      CREATE TABLE emergency_alerts (
        id TEXT PRIMARY KEY,
        farm_id TEXT NOT NULL,
        alert_type TEXT NOT NULL,
        description TEXT,
        created_by TEXT,
        created_at TEXT NOT NULL,
        sent_at TEXT
      )
    ''');

    // جدول طلبات التخريج (approvals)
    // الأعمدة موحّدة مع جدول الخادم dispatch_requests لتمكين المزامنة.
    await db.execute('''
      CREATE TABLE dispatch_requests (
        id TEXT PRIMARY KEY,
        farm_id TEXT NOT NULL,
        flock_id TEXT,
        customer_id TEXT,
        cartons INTEGER NOT NULL DEFAULT 0,
        trays INTEGER NOT NULL DEFAULT 0,
        total_eggs INTEGER NOT NULL DEFAULT 0,
        stock_eggs INTEGER NOT NULL DEFAULT 0,
        status TEXT NOT NULL DEFAULT 'pending',
        worker_id TEXT,
        notes TEXT,
        decided_at TEXT,
        decided_by TEXT,
        sync_status TEXT DEFAULT 'pending',
        version INTEGER NOT NULL DEFAULT 1,
        deleted_at TEXT,
        created_at TEXT NOT NULL,
        updated_at TEXT
      )
    ''');

    // جدول الأرصدة الافتتاحية للقطعان القديمة
    await db.execute('''
      CREATE TABLE opening_balances (
        id TEXT PRIMARY KEY,
        farm_id TEXT NOT NULL,
        flock_id TEXT NOT NULL,
        created_at TEXT NOT NULL,
        eggs_produced INTEGER DEFAULT 0,
        eggs_dispatched INTEGER DEFAULT 0,
        feed_consumed_kg REAL DEFAULT 0,
        initial_birds INTEGER DEFAULT 0,
        mortality_count INTEGER DEFAULT 0,
        total_payments REAL DEFAULT 0,
        total_revenues REAL DEFAULT 0,
        sections TEXT,
        is_aggregated INTEGER DEFAULT 0,
        as_of_date TEXT
      )
    ''');

    // جدول تعارضات المزامنة
    await db.execute('''
      CREATE TABLE conflicts (
        id TEXT PRIMARY KEY,
        table_name TEXT NOT NULL,
        record_id TEXT NOT NULL,
        client_data TEXT,
        server_data TEXT,
        status TEXT NOT NULL DEFAULT 'pending',
        suggested_action TEXT,
        resolution TEXT,
        created_at TEXT NOT NULL,
        resolved_at TEXT,
        ignored_at TEXT
      )
    ''');

    // جدول الإيرادات (للمدير فقط)
    await db.execute('''
      CREATE TABLE revenue (
        id TEXT PRIMARY KEY,
        farm_id TEXT NOT NULL,
        date TEXT NOT NULL,
        category TEXT NOT NULL,
        description TEXT,
        amount REAL NOT NULL DEFAULT 0,
        currency TEXT DEFAULT 'dollar',
        exchange_rate REAL,
        quantity REAL,
        unit TEXT,
        reference_id TEXT,
        worker_id TEXT,
        sync_status TEXT DEFAULT 'synced',
        version INTEGER DEFAULT 1,
        deleted_at TEXT,
        created_at TEXT,
        updated_at TEXT
      )
    ''');

    // فهارس للأداء
    await db.execute(
        'CREATE INDEX idx_egg_production_sync ON egg_production(sync_status)');
    await db.execute(
        'CREATE INDEX idx_egg_production_date ON egg_production(date)');
    await db.execute(
        'CREATE INDEX idx_egg_production_farm_date ON egg_production(farm_id, date)');
    await db
        .execute('CREATE INDEX idx_mortality_sync ON mortality(sync_status)');
    await db.execute(
        'CREATE INDEX idx_mortality_farm_date ON mortality(farm_id, date)');
    await db.execute('CREATE INDEX idx_mortality_flock ON mortality(flock_id)');
    await db.execute(
        'CREATE INDEX idx_feed_consumption_sync ON feed_consumption(sync_status)');
    await db.execute(
        'CREATE INDEX idx_feed_consumption_farm_date ON feed_consumption(farm_id, date)');
    await db.execute(
        'CREATE INDEX idx_feed_received_sync ON feed_received(sync_status)');
    await db.execute(
        'CREATE INDEX idx_feed_received_farm_date ON feed_received(farm_id, date)');
    await db.execute(
        'CREATE INDEX idx_egg_dispatch_sync ON egg_dispatch(sync_status)');
    await db.execute(
        'CREATE INDEX idx_egg_dispatch_farm_date ON egg_dispatch(farm_id, date)');
    await db.execute(
        'CREATE INDEX idx_egg_dispatch_customer ON egg_dispatch(customer_id)');
    await db.execute(
        'CREATE INDEX idx_medications_sync ON medications(sync_status)');
    await db.execute(
        'CREATE INDEX idx_medications_farm_date ON medications(farm_id, date)');
    await db.execute('CREATE INDEX idx_customers_farm ON customers(farm_id)');
    await db.execute(
        'CREATE INDEX idx_payments_farm_date ON payments(farm_id, date)');
    await db
        .execute('CREATE INDEX idx_payments_customer ON payments(customer_id)');
    await db.execute(
        'CREATE INDEX idx_expenses_farm_date ON expenses(farm_id, date)');
    await db.execute(
        'CREATE INDEX idx_revenue_farm_date ON revenue(farm_id, date)');
    await db.execute(
        'CREATE INDEX idx_inventory_items_farm ON inventory_items(farm_id)');
    await db.execute(
        'CREATE INDEX idx_inventory_tx_item ON inventory_transactions(item_id)');
    await db
        .execute('CREATE INDEX idx_sync_queue_status ON sync_queue(status)');
    await db.execute(
        'CREATE INDEX idx_dispatch_requests_farm ON dispatch_requests(farm_id)');
    await db.execute(
        'CREATE INDEX idx_dispatch_requests_status ON dispatch_requests(status)');
  }

  /// ترقية قاعدة البيانات
  static Future<void> _onUpgrade(
      Database db, int oldVersion, int newVersion) async {
    // v2: إضافة جدول المدفوعات
    if (oldVersion < 2) {
      await db.execute('''
        CREATE TABLE IF NOT EXISTS payments (
          id TEXT PRIMARY KEY,
          farm_id TEXT NOT NULL,
          dispatch_id TEXT,
          customer_id TEXT NOT NULL,
          date TEXT NOT NULL,
          price_per_carton REAL NOT NULL DEFAULT 0,
          total_due REAL NOT NULL DEFAULT 0,
          amount_paid REAL NOT NULL DEFAULT 0,
          payment_method TEXT NOT NULL DEFAULT 'cash',
          due_date TEXT,
          notes TEXT,
          manager_id TEXT NOT NULL,
          created_at TEXT NOT NULL
        )
      ''');
    }

    // v3: المصروفات والمخزون والإعدادات
    if (oldVersion < 3) {
      await db.execute('''
        CREATE TABLE IF NOT EXISTS expenses (
          id TEXT PRIMARY KEY,
          farm_id TEXT NOT NULL,
          date TEXT NOT NULL,
          category TEXT NOT NULL,
          description TEXT,
          amount REAL NOT NULL DEFAULT 0,
          sync_status TEXT DEFAULT 'synced',
          created_at TEXT
        )
      ''');
      await db.execute('''
        CREATE TABLE IF NOT EXISTS inventory_items (
          id TEXT PRIMARY KEY,
          farm_id TEXT NOT NULL,
          name TEXT NOT NULL,
          unit TEXT NOT NULL DEFAULT 'piece',
          quantity REAL NOT NULL DEFAULT 0,
          low_stock_threshold REAL NOT NULL DEFAULT 5,
          notes TEXT,
          system_key TEXT,
          updated_at TEXT
        )
      ''');
      await db.execute('''
        CREATE TABLE IF NOT EXISTS inventory_transactions (
          id TEXT PRIMARY KEY,
          item_id TEXT NOT NULL,
          date TEXT NOT NULL,
          type TEXT NOT NULL,
          quantity REAL NOT NULL,
          note TEXT,
          user_id TEXT
        )
      ''');
      await db.execute('''
        CREATE TABLE IF NOT EXISTS app_settings (
          key TEXT PRIMARY KEY,
          value TEXT
        )
      ''');
    }

    // v4: تخزين بيانات المستخدم للجلسة + ملاحظات العامل المحلية
    if (oldVersion < 4) {
      if (!await _columnExists(db, 'session', 'user_json')) {
        await db.execute('ALTER TABLE session ADD COLUMN user_json TEXT');
      }
      await db.execute('''
        CREATE TABLE IF NOT EXISTS worker_notes (
          id TEXT PRIMARY KEY,
          content TEXT,
          audio_path TEXT,
          created_at TEXT NOT NULL
        )
      ''');
    }

    // v5: تذكيرات العامل الخاصة + رقم العنبر في إنتاج البيض
    if (oldVersion < 5) {
      await db.execute('''
        CREATE TABLE IF NOT EXISTS worker_reminders (
          id TEXT PRIMARY KEY,
          title TEXT NOT NULL,
          body TEXT,
          created_at TEXT NOT NULL
        )
      ''');
      // إضافة عمود العنبر بأمان (قد يكون موجوداً في نسخ أقدم)
      try {
        await db.execute(
            'ALTER TABLE egg_production ADD COLUMN section_no INTEGER');
      } on Exception catch (e) {
        debugPrint('madjana: migration v5 egg_production.section_no: $e');
      }
    }

    // v6: وزن الصحن في التخريج (وزن 30 بيضة بالكيلوغرام)
    if (oldVersion < 6) {
      if (!await _columnExists(db, 'egg_dispatch', 'tray_weight_kg')) {
        await db
            .execute('ALTER TABLE egg_dispatch ADD COLUMN tray_weight_kg REAL');
      }
    }
    // v7: سعر كيلوغرام العلف المستلم (تسعير المدير)
    if (oldVersion < 7) {
      if (!await _columnExists(db, 'feed_received', 'price_per_kg')) {
        await db
            .execute('ALTER TABLE feed_received ADD COLUMN price_per_kg REAL');
      }
    }
    // v8: أعمدة مفقودة + فهارس إضافية
    if (oldVersion < 8) {
      // إضافة updated_at للجداول التي تفتقر إليه (لحل التعارض في المزامنة)
      for (final table in [
        'mortality',
        'feed_consumption',
        'feed_received',
        'egg_dispatch',
        'medications'
      ]) {
        try {
          await db.execute('ALTER TABLE $table ADD COLUMN updated_at TEXT');
        } on Exception catch (e) {
          debugPrint('madjana: migration v8 add updated_at to $table: $e');
        }
      }
      // إضافة sync_status للجداول التي تفتقر إليه
      for (final table in ['customers', 'payments']) {
        try {
          await db.execute(
              'ALTER TABLE $table ADD COLUMN sync_status TEXT DEFAULT \'synced\'');
        } on Exception catch (e) {
          debugPrint('madjana: migration v8 add sync_status to $table: $e');
        }
      }
      // فهارس إضافية
      for (final idx in [
        'CREATE INDEX IF NOT EXISTS idx_egg_production_farm_date ON egg_production(farm_id, date)',
        'CREATE INDEX IF NOT EXISTS idx_mortality_farm_date ON mortality(farm_id, date)',
        'CREATE INDEX IF NOT EXISTS idx_mortality_flock ON mortality(flock_id)',
        'CREATE INDEX IF NOT EXISTS idx_feed_consumption_farm_date ON feed_consumption(farm_id, date)',
        'CREATE INDEX IF NOT EXISTS idx_feed_received_sync ON feed_received(sync_status)',
        'CREATE INDEX IF NOT EXISTS idx_feed_received_farm_date ON feed_received(farm_id, date)',
        'CREATE INDEX IF NOT EXISTS idx_egg_dispatch_sync ON egg_dispatch(sync_status)',
        'CREATE INDEX IF NOT EXISTS idx_egg_dispatch_farm_date ON egg_dispatch(farm_id, date)',
        'CREATE INDEX IF NOT EXISTS idx_egg_dispatch_customer ON egg_dispatch(customer_id)',
        'CREATE INDEX IF NOT EXISTS idx_medications_sync ON medications(sync_status)',
        'CREATE INDEX IF NOT EXISTS idx_medications_farm_date ON medications(farm_id, date)',
        'CREATE INDEX IF NOT EXISTS idx_customers_farm ON customers(farm_id)',
        'CREATE INDEX IF NOT EXISTS idx_payments_farm_date ON payments(farm_id, date)',
        'CREATE INDEX IF NOT EXISTS idx_payments_customer ON payments(customer_id)',
        'CREATE INDEX IF NOT EXISTS idx_expenses_farm_date ON expenses(farm_id, date)',
        'CREATE INDEX IF NOT EXISTS idx_inventory_items_farm ON inventory_items(farm_id)',
        'CREATE INDEX IF NOT EXISTS idx_inventory_tx_item ON inventory_transactions(item_id)',
        'CREATE INDEX IF NOT EXISTS idx_sync_queue_status ON sync_queue(status)',
      ]) {
        try {
          await db.execute(idx);
        } on Exception catch (e) {
          debugPrint('madjana: migration v8 create index: $e');
        }
      }
    }
    // v9: جدول طلبات التخريج
    if (oldVersion < 9) {
      await db.execute('''
            CREATE TABLE IF NOT EXISTS dispatch_requests (
              id TEXT PRIMARY KEY,
              farm_id TEXT NOT NULL,
              flock_id TEXT,
              customer_id TEXT,
              cartons INTEGER NOT NULL DEFAULT 0,
              trays INTEGER NOT NULL DEFAULT 0,
              total_eggs INTEGER NOT NULL DEFAULT 0,
              stock_eggs INTEGER NOT NULL DEFAULT 0,
              status TEXT NOT NULL DEFAULT 'pending',
              worker_id TEXT,
              notes TEXT,
              decided_at TEXT,
              decided_by TEXT,
              sync_status TEXT DEFAULT 'pending',
              version INTEGER NOT NULL DEFAULT 1,
              deleted_at TEXT,
              created_at TEXT NOT NULL,
              updated_at TEXT
            )
          ''');
      try {
        await db.execute(
            'CREATE INDEX IF NOT EXISTS idx_dispatch_requests_farm ON dispatch_requests(farm_id)');
      } on Exception catch (e) {
        debugPrint('madjana: migration v9 idx_dispatch_requests_farm: $e');
      }
      try {
        await db.execute(
            'CREATE INDEX IF NOT EXISTS idx_dispatch_requests_status ON dispatch_requests(status)');
      } on Exception catch (e) {
        debugPrint('madjana: migration v9 idx_dispatch_requests_status: $e');
      }
    }
    // v10: أعمدة مفقودة في _onCreate
    if (oldVersion < 10) {
      try {
        await db.execute('ALTER TABLE expenses ADD COLUMN updated_at TEXT');
      } on Exception catch (e) {
        debugPrint('madjana: migration v10 expenses.updated_at: $e');
      }
      try {
        await db.execute(
            'ALTER TABLE flocks ADD COLUMN sections_count INTEGER DEFAULT 1');
      } on Exception catch (e) {
        debugPrint('madjana: migration v10 flocks.sections_count: $e');
      }
    }
    // v11: الأرصدة الافتتاحية للقطعان القديمة
    if (oldVersion < 11) {
      await db.execute('''
            CREATE TABLE IF NOT EXISTS opening_balances (
              id TEXT PRIMARY KEY,
              farm_id TEXT NOT NULL,
              flock_id TEXT NOT NULL,
              created_at TEXT NOT NULL,
              eggs_produced INTEGER DEFAULT 0,
              eggs_dispatched INTEGER DEFAULT 0,
              feed_consumed_kg REAL DEFAULT 0,
              initial_birds INTEGER DEFAULT 0,
              mortality_count INTEGER DEFAULT 0,
              total_payments REAL DEFAULT 0,
              total_revenues REAL DEFAULT 0,
              sections TEXT,
              is_aggregated INTEGER DEFAULT 0,
              as_of_date TEXT
            )
          ''');
    }
    // v12: كاش المستخدمين + أعمدة المزامنة للزبائن
    if (oldVersion < 12) {
      await db.execute('''
            CREATE TABLE IF NOT EXISTS users (
              id TEXT PRIMARY KEY,
              farm_id TEXT NOT NULL,
              name TEXT NOT NULL,
              phone TEXT NOT NULL,
              role TEXT NOT NULL DEFAULT 'worker',
              created_at TEXT NOT NULL
            )
          ''');
      try {
        await db.execute(
            'ALTER TABLE customers ADD COLUMN sync_status TEXT DEFAULT \'synced\'');
      } on Exception catch (e) {
        debugPrint('madjana: migration v12 customers.sync_status: $e');
      }
      try {
        await db.execute('ALTER TABLE customers ADD COLUMN updated_at TEXT');
      } on Exception catch (e) {
        debugPrint('madjana: migration v12 customers.updated_at: $e');
      }
    }
    // v13: أعمدة المزامنة المفقودة في جدول المدفوعات
    // (كانت مفقودة في _onCreate مما كسر getPendingRecords – أصلحناها)
    if (oldVersion < 13) {
      try {
        await db.execute(
            'ALTER TABLE payments ADD COLUMN sync_status TEXT DEFAULT \'synced\'');
      } on Exception catch (e) {
        debugPrint('madjana: migration v13 payments.sync_status: $e');
      }
      try {
        await db.execute('ALTER TABLE payments ADD COLUMN updated_at TEXT');
      } on Exception catch (e) {
        debugPrint('madjana: migration v13 payments.updated_at: $e');
      }
    }
    // v14: version + deleted_at للجداول التشغيلية (version-based conflict detection)
    if (oldVersion < 14) {
      final tables = [
        'egg_production',
        'mortality',
        'feed_consumption',
        'feed_received',
        'egg_dispatch',
        'medications',
        'customers',
        'flocks',
        'expenses',
        'payments',
      ];
      for (final table in tables) {
        try {
          await db.execute(
              'ALTER TABLE $table ADD COLUMN version INTEGER DEFAULT 1');
        } on Exception catch (e) {
          debugPrint('madjana: migration v14 add version to $table: $e');
        }
        try {
          await db.execute('ALTER TABLE $table ADD COLUMN deleted_at TEXT');
        } on Exception catch (e) {
          debugPrint('madjana: migration v14 add deleted_at to $table: $e');
        }
      }
      // section_no for mortality/feed_consumption/feed_received
      try {
        await db.execute('ALTER TABLE mortality ADD COLUMN section_no INTEGER');
      } on Exception catch (e) {
        debugPrint('madjana: migration v14 mortality.section_no: $e');
      }
      try {
        await db.execute(
            'ALTER TABLE feed_consumption ADD COLUMN section_no INTEGER');
      } on Exception catch (e) {
        debugPrint('madjana: migration v14 feed_consumption.section_no: $e');
      }
      try {
        await db
            .execute('ALTER TABLE feed_received ADD COLUMN section_no INTEGER');
      } on Exception catch (e) {
        debugPrint('madjana: migration v14 feed_received.section_no: $e');
      }
    }
    // v15: flock_id for feed_consumption + medications
    if (oldVersion < 15) {
      try {
        await db
            .execute('ALTER TABLE feed_consumption ADD COLUMN flock_id TEXT');
      } on Exception catch (e) {
        debugPrint('madjana: migration v15 feed_consumption.flock_id: $e');
      }
      try {
        await db.execute('ALTER TABLE medications ADD COLUMN flock_id TEXT');
      } on Exception catch (e) {
        debugPrint('madjana: migration v15 medications.flock_id: $e');
      }
    }
    // v16: سجل عمليات المزامنة + أعمدة إعادة المحاولة في sync_queue
    if (oldVersion < 16) {
      await db.execute('''
            CREATE TABLE IF NOT EXISTS sync_history (
              id TEXT PRIMARY KEY,
              created_at TEXT NOT NULL,
              uploaded INTEGER DEFAULT 0,
              downloaded INTEGER DEFAULT 0,
              failed INTEGER DEFAULT 0,
              errored_tables TEXT,
              error_message TEXT
            )
          ''');
      if (!await _columnExists(db, 'sync_queue', 'last_error_code')) {
        await db
            .execute('ALTER TABLE sync_queue ADD COLUMN last_error_code TEXT');
      }
      if (!await _columnExists(db, 'sync_queue', 'next_retry_at')) {
        await db
            .execute('ALTER TABLE sync_queue ADD COLUMN next_retry_at TEXT');
      }
    }

    // v16+: جدول تتبع آخر إصدار مُستلم من الخادم (للسحب التزايدي)
    await db.execute('''
          CREATE TABLE IF NOT EXISTS sync_state (
            id TEXT PRIMARY KEY DEFAULT 'local',
            last_pulled_version INTEGER DEFAULT 0,
            updated_at TEXT NOT NULL
          )
        ''');

    // v28: حالة آخر مصالحة حذف — منفصلة عن sync_state (watermark السحب)
    await db.execute('''
          CREATE TABLE IF NOT EXISTS sync_reconcile_state (
            farm_id TEXT PRIMARY KEY,
            updated_at TEXT NOT NULL
          )
        ''');

    // v17: جدول تعارضات المزامنة (مراجعة يدوية للنزاعات)
    await db.execute('''
          CREATE TABLE IF NOT EXISTS conflicts (
            id TEXT PRIMARY KEY,
            table_name TEXT NOT NULL,
            record_id TEXT NOT NULL,
            client_data TEXT,
            server_data TEXT,
            status TEXT NOT NULL DEFAULT 'pending',
            suggested_action TEXT,
            resolution TEXT,
            created_at TEXT NOT NULL,
            resolved_at TEXT,
            ignored_at TEXT
          )
        ''');

    // v17: إضافة is_active للمستخدمين
    if (!await _columnExists(db, 'users', 'is_active')) {
      await db.execute(
          'ALTER TABLE users ADD COLUMN is_active INTEGER NOT NULL DEFAULT 1');
    }

    // v18: عمود operation_id المستقل لكل عملية (فصل هوية العملية عن هوية السجل)
    if (!await _columnExists(db, 'sync_queue', 'operation_id')) {
      await db.execute('ALTER TABLE sync_queue ADD COLUMN operation_id TEXT');
      // backfill: في قواعد البيانات القديمة operation_id == id
      await db.execute(
          'UPDATE sync_queue SET operation_id = id WHERE operation_id IS NULL OR operation_id = \'\'');
    }

    // v19: عمود version لعناصر المخزون لدعم OCC في المزامنة
    if (oldVersion < 19) {
      if (!await _columnExists(db, 'inventory_items', 'version')) {
        await db.execute(
            'ALTER TABLE inventory_items ADD COLUMN version INTEGER DEFAULT 1');
      }
    }

    // v20: عمود فلوك_Id لاستلام العلف وتخريج البيض (تخصيص القطيع)
    if (oldVersion < 20) {
      if (!await _columnExists(db, 'feed_received', 'flock_id')) {
        await db.execute('ALTER TABLE feed_received ADD COLUMN flock_id TEXT');
      }
      if (!await _columnExists(db, 'egg_dispatch', 'flock_id')) {
        await db.execute('ALTER TABLE egg_dispatch ADD COLUMN flock_id TEXT');
      }
    }

    // v21: العملة وسعر الصرف للقبض والمصروفات + شراء صحون الكرتون بالربطات
    if (oldVersion < 21) {
      // payments
      if (!await _columnExists(db, 'payments', 'currency')) {
        await db.execute(
            "ALTER TABLE payments ADD COLUMN currency TEXT DEFAULT 'dollar'");
      }
      if (!await _columnExists(db, 'payments', 'exchange_rate')) {
        await db.execute('ALTER TABLE payments ADD COLUMN exchange_rate REAL');
      }
      // expenses
      if (!await _columnExists(db, 'expenses', 'currency')) {
        await db.execute(
            "ALTER TABLE expenses ADD COLUMN currency TEXT DEFAULT 'dollar'");
      }
      if (!await _columnExists(db, 'expenses', 'exchange_rate')) {
        await db.execute('ALTER TABLE expenses ADD COLUMN exchange_rate REAL');
      }
      if (!await _columnExists(db, 'expenses', 'carton_bundles')) {
        await db
            .execute('ALTER TABLE expenses ADD COLUMN carton_bundles INTEGER');
      }
    }

    // v22: جدول الإيرادات
    if (oldVersion < 22) {
      await db.execute('''
            CREATE TABLE IF NOT EXISTS revenue (
              id TEXT PRIMARY KEY,
              farm_id TEXT NOT NULL,
              date TEXT NOT NULL,
              category TEXT NOT NULL,
              description TEXT,
              amount REAL NOT NULL DEFAULT 0,
              currency TEXT DEFAULT 'dollar',
              exchange_rate REAL,
              quantity REAL,
              unit TEXT,
              reference_id TEXT,
              worker_id TEXT,
              sync_status TEXT DEFAULT 'synced',
              version INTEGER DEFAULT 1,
              deleted_at TEXT,
              created_at TEXT,
              updated_at TEXT
            )
          ''');
      try {
        await db.execute(
            'CREATE INDEX IF NOT EXISTS idx_revenue_farm_date ON revenue(farm_id, date)');
      } on Exception catch (e) {
        debugPrint('madjana: migration v22 idx_revenue_farm_date: $e');
      }
    }

    // v23: عمود farm_id لطابور المزامنة — يمنع رفع سجلات مدجنة أخرى
    // أثناء جلسة مزرعة مختلفة (تلوث متقاطع بين المداجن على نفس الجهاز).
    if (oldVersion < 23) {
      if (!await _columnExists(db, 'sync_queue', 'farm_id')) {
        await db.execute('ALTER TABLE sync_queue ADD COLUMN farm_id TEXT');
      }
    }

    // v24: جدول تنبيهات الطوارئ المحلية (offline-first للعامل)
    if (oldVersion < 24) {
      await db.execute('''
            CREATE TABLE IF NOT EXISTS emergency_alerts (
              id TEXT PRIMARY KEY,
              farm_id TEXT NOT NULL,
              alert_type TEXT NOT NULL,
              description TEXT,
              created_by TEXT,
              created_at TEXT NOT NULL,
              sent_at TEXT
            )
          ''');
    }

    // v25: is_global للزبائن المشتركين بين المداجن
    if (oldVersion < 25) {
      if (!await _columnExists(db, 'customers', 'is_global')) {
        await db.execute(
            'ALTER TABLE customers ADD COLUMN is_global INTEGER DEFAULT 0');
      }
    }

    // v27: جدول تسويات رصيد المخزون (مزامن مع الخادم - للمدير)
    if (oldVersion < 27) {
      if (!await _tableExists(db, 'stock_adjustments')) {
        await db.execute('''
              CREATE TABLE IF NOT EXISTS stock_adjustments (
              id TEXT PRIMARY KEY,
              farm_id TEXT NOT NULL,
              stock_type TEXT NOT NULL,
              delta_qty REAL NOT NULL,
              reason TEXT,
              notes TEXT,
              date TEXT NOT NULL,
              manager_id TEXT NOT NULL,
              sync_status TEXT DEFAULT 'synced',
              version INTEGER DEFAULT 1,
              deleted_at TEXT,
              created_at TEXT NOT NULL,
              updated_at TEXT NOT NULL
            )
          ''');
      }
    }

    // v29: العدة والأجهزة per-flock. مرجع فقط — الكمية تبقى في المخزون
    // العام ولا تُقسَّم بين القطعان (قرار المستخدم: مرجع بلا حصر).
    if (oldVersion < 29) {
      if (!await _columnExists(db, 'inventory_items', 'flock_id')) {
        await db
            .execute('ALTER TABLE inventory_items ADD COLUMN flock_id TEXT');
      }
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_inventory_items_flock '
        'ON inventory_items(flock_id)',
      );
    }

    // v30: سجل إصدار المخطط المحلي + تسجيل الإصدار الحالي (بعد أي ترقية).
    // إدخالٌ واحد — يُكتب فوق الشق السابق، فالقيمة الأخيرة هي الصحيحة.
    if (oldVersion < 30) {
      await db.execute('''
            CREATE TABLE IF NOT EXISTS local_schema_meta (
              key TEXT PRIMARY KEY,
              value TEXT
            )
          ''');
      await db.insert(
        'local_schema_meta',
        {'key': 'schema_version', 'value': '$_dbVersion'},
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }

    // v31: مفتاح العنصر النظامي لمخزون صحون/كراتين الكرتون
    // (trays_empty / trays_filled) — يلزم محلياً للعرض وترشيح المزامنة
    // فقط، ولا يُحتسب رصيده محلياً.
    //
    // ─── لماذا لا يُحدَّث رصيد الصحون محلياً (دين معماري معروف) ───
    // الخادم هو **مصدر الحقيقة الوحيد** لكمية هذين العنصرين: مشغّلات
    // `supabase/migrations/20261003002900_inventory_trays_tracking.sql`
    // تعدّل `trays_empty`/`trays_filled` على INSERT/UPDATE/DELETE في
    // `egg_production` و`egg_dispatch` و`expenses`، بمعادلات
    // `CEIL(eggs / eggs_per_tray)` و`Δ(bundles) × trays_per_bundle`.
    //
    // اشتقاق الرصيد محلياً كان سيُنتج **عدّاً مزدوجاً** مؤكَّداً، لسببين:
    //   1. `SupabaseInventoryDatasource.updateItem` يُزيل `quantity` من
    //      الحمولة عمداً (يغيّرها حارس `protect_inventory_quantity` وحده).
    //   2. `InventoryRepositoryImpl.adjustStock` يدفع الحركة للسيرفر فوراً،
    //      فيُطبَّق الأثر مرتين: مرة بمشغّل الإنتاج ومرة بحركة المخزون.
    //
    // الثمن: خرق مؤقت لمبدأ Offline-First — رصيد الصحون لا يتغيّر بلا
    // اتصال، ويظهر متأخراً حتى المزامنة التالية. مقبول الآن لأن البديل
    // (حساب محلي) يفسد الأرقام في كل الحالات لا في حالة الانقطاع فقط.
    //
    // **الشرط قبل تنفيذ حساب محلي:** حجب دفع حركة `adjustStock` لعناصر
    // `system_key != null`، ثم استعمال `EggCalculator.traysForEggs` /
    // `emptyDeltaFromBundles` (مُختبرة ضد معادلات الخادم في
    // `packages/core/test/carton_tray_conversion_test.dart`).
    if (oldVersion < 31) {
      if (!await _columnExists(db, 'inventory_items', 'system_key')) {
        await db.execute(
            'ALTER TABLE inventory_items ADD COLUMN system_key TEXT');
      }
      await db.insert(
        'local_schema_meta',
        {'key': 'schema_version', 'value': '$_dbVersion'},
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }

    // v32: توحيد جدول طلبات التخريج مع الخادم + أعمدة المزامنة.
    //  • requested_cartons/requested_trays → cartons/trays (أسماء الخادم)
    //  • أعمدة جديدة: flock_id, worker_id, total_eggs, stock_eggs,
    //    decided_at, decided_by, notes (كان موجوداً), sync_status, version,
    //    deleted_at — لازمة لعمل push/pull وحلّ الحذف المرحلي.
    // كل خطوة محروسة بـ _columnExists حتى تكون الترقية قابلة لإعادة التنفيذ.
    if (oldVersion < 32) {
      const table = 'dispatch_requests';
      if (await _tableExists(db, table)) {
        // 1) إعادة تسمية الأعمدة القديمة إلى أسماء الخادم (SQLite ≥ 3.25).
        if (await _columnExists(db, table, 'requested_cartons') &&
            !await _columnExists(db, table, 'cartons')) {
          await db.execute(
              'ALTER TABLE $table RENAME COLUMN requested_cartons TO cartons');
        }
        if (await _columnExists(db, table, 'requested_trays') &&
            !await _columnExists(db, table, 'trays')) {
          await db.execute(
              'ALTER TABLE $table RENAME COLUMN requested_trays TO trays');
        }

        // 2) الأعمدة الجديدة — تُضاف واحداً واحداً بحسب الغياب.
        const newColumns = <String, String>{
          'flock_id': 'TEXT',
          'customer_id': 'TEXT',
          'cartons': 'INTEGER NOT NULL DEFAULT 0',
          'trays': 'INTEGER NOT NULL DEFAULT 0',
          'total_eggs': 'INTEGER NOT NULL DEFAULT 0',
          'stock_eggs': 'INTEGER NOT NULL DEFAULT 0',
          'worker_id': 'TEXT',
          'notes': 'TEXT',
          'decided_at': 'TEXT',
          'decided_by': 'TEXT',
          'sync_status': "TEXT DEFAULT 'pending'",
          'version': 'INTEGER NOT NULL DEFAULT 1',
          'deleted_at': 'TEXT',
        };
        for (final entry in newColumns.entries) {
          if (!await _columnExists(db, table, entry.key)) {
            await db.execute(
                'ALTER TABLE $table ADD COLUMN ${entry.key} ${entry.value}');
          }
        }

        // 3) تعبئة total_eggs للصفوف القديمة (كرتون = 360، صحن = 30).
        try {
          await db.execute('''
                UPDATE $table
                   SET total_eggs = (COALESCE(cartons, 0) * 360)
                                  + (COALESCE(trays, 0) * 30)
                 WHERE COALESCE(total_eggs, 0) = 0
                   AND (COALESCE(cartons, 0) > 0 OR COALESCE(trays, 0) > 0)
              ''');
        } on Exception catch (e) {
          debugPrint('madjana: migration v32 backfill total_eggs: $e');
        }
      }

      await db.insert(
        'local_schema_meta',
        {'key': 'schema_version', 'value': '$_dbVersion'},
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }
    // v33: تمييز الأرصدة الافتتاحية الإجمالية (بلا تواريخ) عن الحركات اليومية
    if (oldVersion < 33) {
      const table = 'opening_balances';
      if (await _tableExists(db, table)) {
        // العمودان محليان فقط — الخادم لا يعرفهما، ولا يُرسلان في المزامنة
        // (انظر OpeningBalanceDao._syncPayload).
        if (!await _columnExists(db, table, 'is_aggregated')) {
          await db.execute(
              'ALTER TABLE $table ADD COLUMN is_aggregated INTEGER DEFAULT 0');
        }
        if (!await _columnExists(db, table, 'as_of_date')) {
          await db
              .execute('ALTER TABLE $table ADD COLUMN as_of_date TEXT');
        }
      }

      await db.insert(
        'local_schema_meta',
        {'key': 'schema_version', 'value': '$_dbVersion'},
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }

    // v34: حالة المراجعة للسجلات اليومية (تُملأ من الخادم فقط، قراءة فقط محلياً)
    if (oldVersion < 34) {
      // الأعمدة الأربعة موجودة على الخادم، ولا يُرسل أي منها في المزامنة
      // الصاعدة — تُكتب محلياً من pull فقط.
      const reviewColumns = <String, String>{
        'review_status': "TEXT DEFAULT 'pending'",
        'review_note': 'TEXT',
        'reviewed_at': 'TEXT',
        'reviewed_by': 'TEXT',
      };
      for (final table in const [
        'egg_production',
        'mortality',
        'feed_consumption',
      ]) {
        if (await _tableExists(db, table)) {
          for (final entry in reviewColumns.entries) {
            if (!await _columnExists(db, table, entry.key)) {
              await db.execute(
                  'ALTER TABLE $table ADD COLUMN ${entry.key} ${entry.value}');
            }
          }
        }
      }

      await db.insert(
        'local_schema_meta',
        {'key': 'schema_version', 'value': '$_dbVersion'},
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }

    // v35: مسار الصورة المحلية المعلّقة لسجل النفوق.
    // فشل رفع صورة النافق كان يعني فقدانها نهائياً (لا طابور رفع ولا عمود
    // يحفظ المسار). هذا العمود محلي بالكامل ولا يُرسل في المزامنة الصاعدة.
    if (oldVersion < 35) {
      if (await _tableExists(db, 'mortality')) {
        if (!await _columnExists(db, 'mortality', 'pending_image_path')) {
          await db.execute(
              'ALTER TABLE mortality ADD COLUMN pending_image_path TEXT');
        }
      }

      await db.insert(
        'local_schema_meta',
        {'key': 'schema_version', 'value': '$_dbVersion'},
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }
  }

  /// يتحقق من وجود عمود في جدول (بدلاً من إخفاء أخطاء migration عبر catch عام)
  static Future<bool> _columnExists(
      Database db, String table, String column) async {
    final rows = await db.rawQuery('PRAGMA table_info($table)');
    return rows.any((r) => r['name'] == column);
  }

  /// يتحقق من وجود جدول
  static Future<bool> _tableExists(Database db, String table) async {
    final rows = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type='table' AND name=?",
      [table],
    );
    return rows.isNotEmpty;
  }

  /// إصدار المخطط المحلي الحالي المسجّل في local_schema_meta.
  ///
  /// يُقارن مع current_schema_version() للخادم قبل المزامنة (انظر
  /// مدخلي الإقلاع في التطبيقين). عند غياب السجل (قاعدة قديمة جداً) —
  /// أو فشل القراءة — نعيد الرقم المجمَّع الثابت، فيتطابق الإصدار المحلي
  /// مع ما تعرفه هذه النسخة من الكود ضمناً.
  static Future<int> getLocalSchemaVersion() async {
    try {
      final db = await database;
      final rows = await db.query(
        'local_schema_meta',
        where: 'key = ?',
        whereArgs: ['schema_version'],
        limit: 1,
      );
      if (rows.isNotEmpty) {
        final v = int.tryParse(rows.first['value']?.toString() ?? '');
        if (v != null) return v;
      }
    } on Exception catch (e) {
      // القيمة لا تُقرأ — نعود للرقم المجمَّع.
      debugPrint('madjana: getLocalSchemaVersion: $e');
    }
    return _dbVersion;
  }

  /// مسح قاعدة البيانات (عند تسجيل الخروج)
  static Future<void> clearAll() async {
    final db = await database;
    final tables = [
      'egg_production',
      'mortality',
      'feed_consumption',
      'egg_dispatch',
      'feed_received',
      'medications',
      'customers',
      'medicines_catalog',
      'flocks',
      'users',
      'payments',
      'expenses',
      'revenue',
      'inventory_items',
      'inventory_transactions',
      'stock_adjustments',
      'app_settings',
      'sync_queue',
      'session',
      'worker_notes',
      'worker_reminders',
      'emergency_alerts',
      'dispatch_requests',
      'opening_balances',
      'sync_state',
      'conflicts',
      'local_schema_meta',
    ];
    for (final table in tables) {
      await db.delete(table);
    }
  }

  /// إغلاق قاعدة البيانات
  static Future<void> close() async {
    await _database?.close();
    _database = null;
    _cachedDeviceId = null;
  }

  /// فحص سلامة قاعدة البيانات (PRAGMA integrity_check)
  /// يعيد true إذا كانت القاعدة سليمة.
  static Future<bool> runIntegrityCheck() async {
    try {
      final db = await database;
      final rows = await db.rawQuery('PRAGMA integrity_check');
      if (rows.isEmpty) return false;
      final status = rows.first.values.first?.toString() ?? '';
      return status == 'ok';
    } on Exception {
      return false;
    }
  }

  /// نسخ قاعدة البيانات إلى ملف احتياطي (مع الطابع الزمني)
  /// تُستخدم قبل أي عملية قد تُفقد البيانات (حذف/مسح/إصلاح جذري).
  static Future<String?> backupDatabase() async {
    try {
      final src = await databasePath();
      final file = File(src);
      if (!await file.exists()) return null;

      final now = DateTime.now()
          .toIso8601String()
          .replaceAll(':', '-')
          .replaceAll('.', '-');
      final backupPath = '${src}_backup_$now.db';
      await file.copy(backupPath);

      // نسخ احتياطي منفصل لطلاب المزامنة المعلقة لحماية البيانات غير المرفوعة
      try {
        final db = await database;
        final pendingDir =
            Directory(join(Directory(src).parent.path, 'madjana_backups'));
        await pendingDir.create(recursive: true);
        final pendingFile =
            File(join(pendingDir.path, 'pending_changes_$now.json'));
        final result = await db.rawQuery(
          "SELECT record_id, table_name, action, payload, user_id, status "
          "FROM sync_queue WHERE status != 'synced'",
        );
        if (result.isNotEmpty) {
          await pendingFile.writeAsString(
            const JsonEncoder.withIndent('  ').convert(result),
          );
        }
      } on Exception catch (e) {
        // نسخ الاحتياطي للطابور فشل — لكن نسخة القاعدة نجحت
        debugPrint('madjana: backupDatabase pending-changes copy: $e');
      }

      return backupPath;
    } on Exception {
      return null;
    }
  }

  /// استرجاع آخر نسخة احتياطية (تُستخدم كملاذ أخير بعد تلف مؤكد)
  static Future<bool> restoreLatestBackup() async {
    try {
      final src = await databasePath();
      final dir = Directory(src).parent.path;
      final backups = Directory(dir)
          .listSync()
          .where((e) =>
              e is File &&
              e.path.contains('_backup_') &&
              e.path.endsWith('.db'))
          .cast<File>()
          .toList()
        ..sort((a, b) => b.lastModifiedSync().compareTo(a.lastModifiedSync()));
      if (backups.isEmpty) return false;

      await close();
      await backups.first.copy(src);
      await database;
      return true;
    } on Exception {
      return false;
    }
  }

  // ═══════════════════════════════════════════════════════════════
  // الجسر: كتابات DAOs → sync_queue
  // ═══════════════════════════════════════════════════════════════

  /// معرّف المزرعة النشطة من جدول الجلسة — يُربط طابور المزامنة بالمزرعة
  /// كي لا تُرفع سجلات مزرعة أثناء جلسة مزرعة أخرى.
  static Future<String> getActiveFarmId() async {
    try {
      final db = await database;
      final session = await db.query('session', where: 'id = 1', limit: 1);
      if (session.isNotEmpty) {
        final farmId = session.first['farm_id']?.toString() ?? '';
        if (farmId.isNotEmpty) return farmId;
      }
    } on Exception catch (e) {
      debugPrint('madjana: getActiveFarmId: $e');
    }
    return '';
  }

  /// إدخال تغيير في طابور المزامنة بعد كل عملية كتابة محلية.
  /// تقرأ user_id/farm_id من جدول الجلسة، وتولّد operation_id فريداً.
  /// يstrip الأعمدة النظامية (sync_status, deleted_at) من الـ payload.
  ///
  /// [farmId] يتجاوز مزرعة الجلسة. يجب تمريره من النمذج نفسه (`flock.farmId`)
  /// في عمليات INSERT: الجلسة قد تكون على مزرعة أخرى وقت الحفظ، فالاعتماد
  /// عليها كان يُسجّل السجل تحت المزرعة النشطة بدل مزرعته الحقيقية — وهو ما
  /// أنشأ قطيع «بياض كبير» تحت الجرار بدل نديم بركات.
  /// اتركه null فقط حين تكون مزرعة الجلسة هي مزرعة السجل المؤكد (UPDATE).
  static Future<void> enqueueChange({
    required String tableName,
    required String recordId,
    required String action,
    required Map<String, dynamic> payload,
    int? previousVersion,
    String? farmId,
  }) async {
    try {
      final db = await database;

      // قراءة الجلسة الحالية
      final session = await db.query('session', where: 'id = 1', limit: 1);
      final userId = session.isNotEmpty ? (session.first['user_id'] ?? '') : '';
      final sessionFarmId =
          session.isNotEmpty ? (session.first['farm_id'] ?? '') : '';

      // الأولوية للمزرعة الصريحة من النموذج، ثم مزرعة الجلسة.
      final explicitFarmId = (farmId ?? '').toString().trim();
      final effectiveFarmId =
          explicitFarmId.isNotEmpty ? explicitFarmId : sessionFarmId;

      // توليد operation_id فريد
      final operationId = _generateUniqueId();

      // إزالة الأعمدة النظامية من الـ payload.
      // farm_id يُحذف من الحمولة عمداً: الخادم يستخرجه من صف الطابور
      // (farm_id) أو من data.farm_id، ولا يقبله كعمود قابل للكتابة مباشرة.
      final cleanPayload = Map<String, dynamic>.from(payload)
        ..remove('id')
        ..remove('farm_id')
        ..remove('version')
        ..remove('sync_status')
        ..remove('deleted_at')
        ..remove('created_at')
        ..remove('updated_at');

      // previous_version مطلوب للخادم عند UPDATE/DELETE (OCC).
      // يُحفظ في payload حتى لو كان null لـ INSERT (الخادم لا يقرأه هناك).
      if (previousVersion != null) {
        cleanPayload['previous_version'] = previousVersion;
      }

      final queueRow = <String, dynamic>{
        'id': operationId,
        'operation_id': operationId,
        'table_name': tableName,
        'record_id': recordId,
        'action': action.toUpperCase(),
        'payload': jsonEncode(cleanPayload),
        'user_id': userId,
        'status': 'pending',
        'created_at': DateTime.now().toIso8601String(),
        'updated_at': DateTime.now().toIso8601String(),
      };
      if (effectiveFarmId.toString().trim().isNotEmpty) {
        queueRow['farm_id'] = effectiveFarmId;
      }
      await db.insert('sync_queue', queueRow);
    } on Exception {
      // لا نبتلع فشل إدراج الطابور: الحفظ المحلي نجح لكن السجل لن يُرفع
      // للخادم أبداً. نعيد رمي الخطأ حتى يظهر للمستخدم بدل فقدان صامت.
      rethrow;
    }
  }

  /// توليد معرّف فريد ( UUID-like ) باستخدام timestamp + أرقام عشوائية
  static String _generateUniqueId() {
    final ts = DateTime.now().microsecondsSinceEpoch.toRadixString(36);
    final rand = Random.secure().nextInt(0xFFFFFFFF).toRadixString(36);
    return '$ts-$rand';
  }
}
