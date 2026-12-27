import 'google_drive_api.dart';
import '../sync/google_drive_auth.dart';

/// Public diagnostic identifiers only. No raw server responses, exceptions,
/// request URLs, account IDs, attachment names or note content are displayed.
String googleDriveDiagnostic(Object error, {required bool russian}) {
  final String phase;
  final String detail;
  final String message;
  if (error is DriveApiException) {
    phase = error.phase ?? 'request';
    detail = error.status == 0
        ? 'NETWORK'
        : error.status >= 100 && error.status <= 599
        ? 'HTTP ${error.status}'
        : 'HTTP';
    message = russian
        ? 'Ошибка запроса Google Drive.'
        : 'Google Drive request failed.';
  } else if (error is DriveFormatException) {
    phase = error.phase;
    detail = 'INTEGRITY';
    message = russian
        ? 'Проверка данных Google Drive не пройдена.'
        : 'Google Drive data validation failed.';
  } else if (error is DriveAuthException) {
    phase = 'authorize';
    final diagnostic = error.safeDiagnostic;
    detail = diagnostic.isEmpty
        ? error.code.name
        : '${error.code.name} · $diagnostic';
    message = russian
        ? 'Ошибка авторизации Google Drive.'
        : 'Google Drive authorization failed.';
  } else {
    phase = 'sync';
    detail = error is FormatException ? 'INTEGRITY' : 'LOCAL';
    message = russian
        ? 'Не удалось выполнить операцию Google Drive.'
        : 'Google Drive operation failed.';
  }
  // Restrict phase to our own static identifiers even if a future adapter
  // accidentally supplies raw metadata.
  const allowed = {
    'authorize',
    'root',
    'list',
    'metadata',
    'verify-metadata',
    'verify-content',
    'upload-multipart',
    'upload-resumable',
    'put-immutable',
    'request',
    'sync',
    'object',
    'commit',
  };
  final parts = phase.split('/');
  final safePhase =
      parts.isNotEmpty && parts.length <= 3 && parts.every(allowed.contains)
      ? phase
      : 'sync';
  return '$message [$safePhase · $detail]';
}
