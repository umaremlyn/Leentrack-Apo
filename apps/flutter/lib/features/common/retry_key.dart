import 'package:uuid/uuid.dart';

/// One operation id per *intention*, so a retry after a dropped connection is recognised by the server and never done twice.
/// Same content → same id (the server answers "already done"). Changed content → a new id (it is a different request).
class RetryKey {
  RetryKey([String Function()? newId]) : _newId = newId ?? (() => const Uuid().v4());
  final String Function() _newId;
  String? _fingerprint;
  String? _id;

  String idFor(String fingerprint) {
    if (_id == null || _fingerprint != fingerprint) {
      _id = _newId();
      _fingerprint = fingerprint;
    }
    return _id!;
  }

  /// Call after the server confirmed, so the next payment/order starts fresh.
  void done() {
    _id = null;
    _fingerprint = null;
  }
}
