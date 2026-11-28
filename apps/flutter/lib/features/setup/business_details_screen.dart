import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';

import '../../app/providers.dart';
import '../common/online.dart';

/// Picks a logo from the gallery and returns it as a small `data:` URL the server accepts, or null if cancelled. Replaced in tests.
final logoPickerProvider = Provider<Future<String?> Function()>((ref) => () async {
      final f = await ImagePicker().pickImage(source: ImageSource.gallery, maxWidth: 320, maxHeight: 320, imageQuality: 85);
      if (f == null) return null;
      final bytes = await f.readAsBytes();
      final isPng = bytes.length > 8 && bytes[0] == 0x89 && bytes[1] == 0x50;
      final isJpeg = bytes.length > 3 && bytes[0] == 0xFF && bytes[1] == 0xD8;
      if (!isPng && !isJpeg) throw const FormatException('Please choose a PNG or JPEG picture.');
      return 'data:image/${isPng ? 'png' : 'jpeg'};base64,${base64Encode(bytes)}';
    });

/// "Make it yours": the logo, phone/WhatsApp number, address and bank details that are printed on every receipt and invoice.
/// The server stores them as one record, so this screen always sends all of them back.
class BusinessDetailsScreen extends ConsumerStatefulWidget {
  const BusinessDetailsScreen({super.key});
  @override
  ConsumerState<BusinessDetailsScreen> createState() => _BusinessDetailsScreenState();
}

class _BusinessDetailsScreenState extends ConsumerState<BusinessDetailsScreen> {
  final _phone = TextEditingController();
  final _address = TextEditingController();
  final _email = TextEditingController();
  final _pay = TextEditingController();
  final _footer = TextEditingController();
  String? _logo;
  bool _loaded = false;
  bool _saving = false;
  String? _error;

  String get _path => '/businesses/${ref.read(sessionProvider).work!.membership.businessId}/branding';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final b = Map<String, dynamic>.from((await ref.read(sessionProvider).work!.client.get(_path)).data as Map);
      _phone.text = '${b['phone'] ?? ''}';
      _address.text = '${b['address'] ?? ''}';
      _email.text = '${b['email'] ?? ''}';
      _pay.text = '${b['payment_details'] ?? ''}';
      _footer.text = '${b['footer_note'] ?? ''}';
      _logo = b['logo_data'] as String?;
      _loaded = true;
      _error = null;
    } catch (e) {
      _error = explain(e);
    }
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final w = ref.watch(sessionProvider).work!;
    final scheme = Theme.of(context).colorScheme;
    final canEdit = w.role == 'owner';
    return Scaffold(
      appBar: AppBar(title: const Text('Business details')),
      body: !_loaded
          ? Center(child: _error == null ? const CircularProgressIndicator() : Padding(padding: const EdgeInsets.all(24), child: Column(mainAxisSize: MainAxisSize.min, children: [Text(_error!, key: const Key('online-error'), textAlign: TextAlign.center), TextButton(onPressed: _load, child: const Text('Retry'))])))
          : ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 32), children: [
              Text('These appear on every receipt and invoice you send.', style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant)),
              if (!canEdit) const Padding(padding: EdgeInsets.only(top: 8), child: Text('Only the owner can change these.', key: Key('bd-readonly'))),
              const SizedBox(height: 16),
              Row(children: [
                Container(
                  width: 72,
                  height: 72,
                  decoration: BoxDecoration(color: scheme.primaryContainer, borderRadius: BorderRadius.circular(18)),
                  clipBehavior: Clip.antiAlias,
                  child: _logo == null ? Icon(Icons.storefront_outlined, color: scheme.onPrimaryContainer, size: 32) : Image.memory(base64Decode(_logo!.split(',').last), fit: BoxFit.cover, errorBuilder: (_, _, _) => const Icon(Icons.broken_image_outlined)),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(_logo == null ? 'No logo yet' : 'Your logo', style: Theme.of(context).textTheme.titleSmall),
                    const SizedBox(height: 6),
                    Wrap(spacing: 8, children: [
                      OutlinedButton(key: const Key('bd-logo'), onPressed: canEdit ? _pickLogo : null, style: OutlinedButton.styleFrom(minimumSize: const Size(0, 40)), child: Text(_logo == null ? 'Choose a picture' : 'Change')),
                      if (_logo != null) TextButton(key: const Key('bd-logo-remove'), onPressed: canEdit ? () => setState(() => _logo = null) : null, child: const Text('Remove')),
                    ]),
                  ]),
                ),
              ]),
              const SizedBox(height: 20),
              TextField(key: const Key('bd-phone'), controller: _phone, enabled: canEdit, keyboardType: TextInputType.phone, decoration: const InputDecoration(labelText: 'Phone / WhatsApp number')),
              const SizedBox(height: 12),
              TextField(key: const Key('bd-address'), controller: _address, enabled: canEdit, textCapitalization: TextCapitalization.sentences, decoration: const InputDecoration(labelText: 'Address')),
              const SizedBox(height: 12),
              TextField(key: const Key('bd-email'), controller: _email, enabled: canEdit, keyboardType: TextInputType.emailAddress, decoration: const InputDecoration(labelText: 'Business e-mail (optional)')),
              const SizedBox(height: 12),
              TextField(key: const Key('bd-pay'), controller: _pay, enabled: canEdit, maxLines: 3, decoration: const InputDecoration(labelText: 'How customers pay you', hintText: 'e.g. GTBank · 0123456789 · Ada Stores', helperText: 'Bank name, account number and account name')),
              const SizedBox(height: 12),
              TextField(key: const Key('bd-footer'), controller: _footer, enabled: canEdit, decoration: const InputDecoration(labelText: 'Message at the bottom of receipts (optional)', hintText: 'e.g. Thank you for your patronage')),
              if (canEdit) ...[const SizedBox(height: 24), FilledButton(key: const Key('bd-save'), onPressed: _saving ? null : _save, child: Text(_saving ? 'Saving…' : 'Save'))],
            ]),
    );
  }

  Future<void> _pickLogo() async {
    try {
      final data = await ref.read(logoPickerProvider)();
      if (data != null && mounted) setState(() => _logo = data);
    } on FormatException catch (e) {
      if (mounted) snack(context, e.message);
    } catch (_) {
      if (mounted) snack(context, 'Could not open your pictures.');
    }
  }

  Future<void> _save() async {
    String? clean(TextEditingController c) => c.text.trim().isEmpty ? null : c.text.trim();
    setState(() => _saving = true);
    try {
      await ref.read(sessionProvider).work!.client.send('PUT', _path, body: {
        'logo_data': _logo,
        'phone': clean(_phone),
        'email': clean(_email),
        'address': clean(_address),
        'payment_details': clean(_pay),
        'footer_note': clean(_footer),
      });
      if (mounted) {
        snack(context, 'Saved. It will appear on your next receipt.');
        Navigator.of(context).pop(true);
      }
    } catch (e) {
      if (mounted) snack(context, explain(e));
    }
    if (mounted) setState(() => _saving = false);
  }
}
