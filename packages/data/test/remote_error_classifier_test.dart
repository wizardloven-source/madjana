// ============================================================================
//  remote_error_classifier_test.dart
//  FIX-3: رفض الخادم ليس انقطاعاً.
// ============================================================================
//
//  WHY
//  -------
//  كان `InventoryRepositoryImpl` يلتقط **كل** استثناء بعيد ويُبلّغ عنه
//  بـ`OperationFailure.offlineSaved`، أي «حُفظ محلياً وسيُزامَن». لكن رفض
//  الخادم (كمية غير كافية، صلاحية، قيد تكامل) لا يُصلحه إعادة المحاولة:
//  العملية لم تُنفَّذ ولن تُنفَّذ. المستخدم كان يرى «تم الحفظ» على عملية
//  فشلت، فيظنّ الرصيد تغيّر وهو لم يتغيّر.
//
//  هذا الاختبار يثبّت التصنيف الذي يقوم عليه الإصلاح: أي خطأ يحمل رمز
//  رفض أو رسالة رفض عربية يُصنَّف رفضاً، وأي خطأ شبكة/انقطاع يبقى انقطاعاً.
//  التصنيف محافظ عمداً — الخطأ في اتجاه «انقطاع» يُبقي العمل بلا اتصال
//  يعمل، والخطأ في الاتجاه المعاكس يُخفي عملاً صالحاً.
// ============================================================================
import 'dart:async';
import 'dart:io';

import 'package:data/src/datasources/remote/remote_error_classifier.dart';
import 'package:flutter_test/flutter_test.dart';

/// يحاكي `PostgrestException` بلا استيراد حزمة supabase: الحقلان
/// `code` و`message` هما كل ما يقرأه المصنّف.
class _FakePostgrestException implements Exception {
  _FakePostgrestException(this.message, this.code);
  final String message;
  final String code;
  @override
  String toString() => 'PostgrestException(message: $message, code: $code)';
}

void main() {
  group('RemoteErrorClassifier — رموز SQLSTATE', () {
    test('42501 (صلاحية) رفض', () {
      expect(
        RemoteErrorClassifier.isServerRejection(
          _FakePostgrestException('permission denied for table inventory_items',
              '42501'),
        ),
        isTrue,
      );
    });

    test('P0001 (raise_exception) رفض', () {
      expect(
        RemoteErrorClassifier.isServerRejection(
          _FakePostgrestException(
            'الكمية المتوفرة (10.00) لا تكفي للصرف المطلوب (15)',
            'P0001',
          ),
        ),
        isTrue,
      );
    });

    test('قيود التكامل (23514/23503/23505) رفض', () {
      for (final code in ['23514', '23503', '23505', '23502']) {
        expect(
          RemoteErrorClassifier.isServerRejection(
            _FakePostgrestException('constraint violation', code),
          ),
          isTrue,
          reason: 'الكود $code يجب أن يُعدّ رفضاً',
        );
      }
    });
  });

  group('RemoteErrorClassifier — رسائل دوال المخزون العربية', () {
    test('رسالة الرصيد غير الكافي رفض حتى بلا كود', () {
      // بعض أغلفة PostgREST تفقد الكود وتبقي الرسالة.
      expect(
        RemoteErrorClassifier.isServerRejection(
          Exception('الكمية المتوفرة (10.00) لا تكفي للصرف المطلوب (15)'),
        ),
        isTrue,
      );
    });

    test('رسالة الصلاحية العربية رفض', () {
      expect(
        RemoteErrorClassifier.isServerRejection(
          Exception('غير مصرّح بتعديل مخزون هذه المزرعة'),
        ),
        isTrue,
      );
    });

    test('رسالة كمية غير صالحة رفض', () {
      expect(
        RemoteErrorClassifier.isServerRejection(
          Exception('كمية الحركة يجب أن تكون أكبر من صفر'),
        ),
        isTrue,
      );
    });

    test('رسالة الصنف المحذوف رفض', () {
      expect(
        RemoteErrorClassifier.isServerRejection(
          Exception('الصنف غير موجود أو محذوف'),
        ),
        isTrue,
      );
    });
  });

  group('RemoteErrorClassifier — الانقطاع ليس رفضاً', () {
    test('SocketException انقطاع', () {
      final e = const SocketException('failed host lookup: xyz.supabase.co');
      expect(RemoteErrorClassifier.isServerRejection(e), isFalse);
      expect(RemoteErrorClassifier.isConnectivityError(e), isTrue);
    });

    test('TimeoutException انقطاع', () {
      expect(
        RemoteErrorClassifier.isServerRejection(TimeoutException('slow')),
        isFalse,
      );
    });

    test('StateError من SupabaseClientApiAdapter.offline انقطاع', () {
      // نصّ العميل غير المهيأ في supabase_api.dart.
      final e = StateError('Offline: Supabase غير مهيأة — عملية محلية فقط');
      expect(RemoteErrorClassifier.isServerRejection(e), isFalse);
      expect(RemoteErrorClassifier.isConnectivityError(e), isTrue);
    });

    test('رسالة شبكة نصّية انقطاع', () {
      for (final msg in [
        'ClientException with SocketException: Connection refused',
        'Connection closed before full header was received',
        'Failed host lookup: qjcgsvsarxfmplmsujfs.supabase.co',
      ]) {
        expect(
          RemoteErrorClassifier.isServerRejection(Exception(msg)),
          isFalse,
          reason: '$msg ليست رفض خادم',
        );
      }
    });
  });

  group('RemoteErrorClassifier — استخراج الرسالة', () {
    test('يقرأ حقل message مباشرة', () {
      expect(
        RemoteErrorClassifier.reasonOf(
          _FakePostgrestException('الكمية المتوفرة (5) لا تكفي', 'P0001'),
        ),
        'الكمية المتوفرة (5) لا تكفي',
      );
    });

    test('ينتزع message من toString عندما لا يوجد حقل', () {
      expect(
        RemoteErrorClassifier.reasonOf(
          Exception('PostgrestException(message: غير مصرّح, code: 42501)'),
        ),
        'غير مصرّح',
      );
    });

    test('يعيد null لخطأ بلا رسالة قابلة للقراءة', () {
      // Object عادي toString يعطي شيئاً لا يحمل message.
      expect(RemoteErrorClassifier.reasonOf(Object()), isNull);
    });

    test('يزيل بادئة Exception:', () {
      expect(
        RemoteErrorClassifier.reasonOf(Exception('الصنف غير موجود')),
        'الصنف غير موجود',
      );
    });
  });
}
