import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/business_profile.dart';
import 'providers.dart';

/// The business's type for the open session. Starts from what the server returned at sign-in; [save] stores a new choice.
class BusinessTypeController extends Notifier<String?> {
  @override
  String? build() => ref.watch(sessionProvider.select((s) => s.work?.membership.businessType));

  Future<void> save(String key) async {
    final w = ref.read(sessionProvider).work!;
    await w.client.send('PATCH', '/businesses/${w.membership.businessId}', body: {'business_type': key});
    state = key;
  }
}

final businessTypeProvider = NotifierProvider<BusinessTypeController, String?>(BusinessTypeController.new);

/// Screens read this to decide wording and menus.
final businessProfileProvider = Provider<BusinessProfile>((ref) => BusinessProfile.of(ref.watch(businessTypeProvider)));
