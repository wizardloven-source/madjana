import 'package:core/core.dart';

/// حالة استخدام لحل تعارضات المزامنة يدوياً
class ResolveConflictUseCase {
  final ConflictRepository _conflictRepo;
  final SyncRepository _syncRepo;

  ResolveConflictUseCase(this._conflictRepo, this._syncRepo);

  /// حل تعارض محدد
  /// [resolution] يمكن أن تكون: 'client_wins', 'server_wins', 'merge', 'ignore'
  Future<void> execute(String conflictId, String resolution) async {
    final conflict = await _conflictRepo.getConflictById(conflictId);
    
    if (conflict == null) {
      throw Exception('Conflict not found');
    }

    switch (resolution) {
      case 'client_wins':
        // إعادة إرسال بيانات العميل إلى السيرفر
        await _retrySync(conflict);
        await _conflictRepo.resolveConflict(conflictId, resolution: resolution);
        break;
        
      case 'server_wins':
        // تحديث البيانات المحلية ببيانات السيرفر
        await _applyServerData(conflict);
        await _conflictRepo.resolveConflict(conflictId, resolution: resolution);
        break;
        
      case 'merge':
        // دمج البيانات (يتطلب تدخلاً يدوياً من المستخدم)
        throw Exception('Manual merge not implemented yet. Use client_wins or server_wins.');
        
      case 'ignore':
        await _conflictRepo.ignoreConflict(conflictId);
        break;
        
      default:
        throw Exception('Invalid resolution type: $resolution');
    }
  }

  /// يستخرج `farm_id` من إحدى الحمولتين، ويُفشل الحلّ صراحةً إن لم يجده.
  ///
  /// كان الاستخراج `as String? ?? ''`، أي أن حمولةً بلا `farm_id` تُنتج سجلاً
  /// بمدجنة فارغة يُرسَل إلى الخادم. الدالة الخادمية تُرشّح بالمدجنة، فلا
  /// تُطبَّق العملية — ومع ذلك يظهر للمستخدم «تم حل التعارض بنجاح». هذا هو
  /// أسوأ شكل للفشل: تصريح بالنجاح مع صفر أثر. الاستثناء هنا يجعل الشاشة
  /// تعرض السبب الحقيقي بدل نجاح كاذب.
  String _requireFarmId(ConflictModel conflict, Map<String, dynamic> payload,
      String sourceLabel) {
    final fromPayload = (payload['farm_id'] ?? '').toString().trim();
    if (fromPayload.isNotEmpty) return fromPayload;

    // الحمولة الثانية قد تحمل المزرعة حتى لو كانت الأولى بلا farm_id (مثلاً
    // server_data يحمل صفّاً كاملاً بينما client_data حمولة جزئية).
    final other = identical(payload, conflict.clientData)
        ? conflict.serverData
        : conflict.clientData;
    final fromOther = (other?['farm_id'] ?? '').toString().trim();
    if (fromOther.isNotEmpty) return fromOther;

    throw StateError(
      'بيانات $sourceLabel للتعارض ${conflict.tableName}/${conflict.recordId} '
      'لا تحمل farm_id — لا يمكن إعادة الإرسال إلى مدجنة غير معروفة',
    );
  }

  Future<void> _retrySync(ConflictModel conflict) async {
    // إعادة إنشاء سجل مزامنة جديد
    await _syncRepo.queueChange(
      SyncChangeModel(
        farmId: _requireFarmId(conflict, conflict.clientData, 'الجهاز'),
        tableName: conflict.tableName,
        recordId: conflict.recordId,
        operation: SyncOperation.update, // نعتبرها تحديث
        changedAt: DateTime.now(),
        userId: (conflict.clientData['worker_id'] ??
                conflict.clientData['created_by'])
            as String?,
        payload: conflict.clientData,
      ),
    );
  }

  Future<void> _applyServerData(ConflictModel conflict) async {
    if (conflict.serverData == null) {
      throw Exception('No server data available to apply');
    }

    // إعادة إرسال بيانات السيرفر كـ upsert محلي
    await _syncRepo.queueChange(
      SyncChangeModel(
        farmId: _requireFarmId(conflict, conflict.serverData!, 'السيرفر'),
        tableName: conflict.tableName,
        recordId: conflict.recordId,
        operation: SyncOperation.update,
        changedAt: DateTime.now(),
        userId: (conflict.serverData!['worker_id'] ??
                conflict.serverData!['created_by'])
            as String?,
        payload: conflict.serverData!,
      ),
    );
  }
}

/// حالة استخدام لجلب جميع التعارضات المعلقة
class GetConflictsUseCase {
  final ConflictRepository _conflictRepo;

  GetConflictsUseCase(this._conflictRepo);

  Future<List<ConflictModel>> execute({String? tableName}) async {
    return await _conflictRepo.getAllConflicts(
      tableName: tableName,
      status: 'pending',
    );
  }
}
