import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../common.dart';
import '../../models/platform_model.dart';
import 'package:flutter_hbb/utils/http_service.dart' as http;

// Bizmed: panelde kayıtlı cihazların tüm destek personeliyle ortak özellikleri.

Future<Uri> _panelUri(String path, [Map<String, String>? query]) async {
  final base = Uri.parse("${await bind.mainGetApiServer()}$path");
  return Uri(
      scheme: base.scheme,
      host: base.host,
      port: base.port,
      path: base.path,
      queryParameters: query);
}

Map<String, String> _jsonHeaders() =>
    {...getHttpHeaders(), 'Content-Type': 'application/json'};

/// Cihaz için panelde kayıtlı bağlantı parolası. Yoksa, personel girişi yapılmamışsa
/// ya da panele ulaşılamıyorsa `null` döner ve parola her zamanki gibi sorulur.
Future<String?> bizdeskSharedPassword(String id) async {
  final peerId = id.replaceAll(' ', '').replaceAll(RegExp(r'[\\/]r$'), '');
  if (peerId.isEmpty) return null;
  if (bind.mainGetLocalOption(key: 'access_token').isEmpty) return null;
  try {
    final resp = await http
        .post(await _panelUri('/api/device-password'),
            headers: _jsonHeaders(), body: jsonEncode({'id': peerId}))
        .timeout(const Duration(seconds: 5));
    if (resp.statusCode != 200) return null;
    final password = jsonDecode(decode_http_response(resp))['password'];
    return password is String && password.isNotEmpty ? password : null;
  } catch (e) {
    debugPrint('device password: $e');
    return null;
  }
}

/// Sağ tık > "Özellikler".
Future<void> showBizdeskDeviceProperties(String id) async {
  Map<String, dynamic> info;
  try {
    final resp = await http.get(
        await _panelUri('/api/device-props', {'id': id}),
        headers: getHttpHeaders());
    if (resp.statusCode != 200) throw 'HTTP ${resp.statusCode}';
    info = jsonDecode(decode_http_response(resp)) as Map<String, dynamic>;
    if (info['error'] != null) throw info['error'].toString();
  } catch (e) {
    showToast('Özellikler alınamadı: $e');
    return;
  }

  final alias = TextEditingController(text: (info['alias'] ?? '').toString());
  final note = TextEditingController(text: (info['note'] ?? '').toString());
  final password = TextEditingController();
  final groups = <String, String>{'': 'Grupsuz'};
  for (final g in (info['groups'] as List? ?? const [])) {
    groups[g['id'].toString()] = g['name'].toString();
  }
  var groupId = (info['group_id'] ?? '').toString();
  if (!groups.containsKey(groupId)) groupId = '';
  final hasCustomers = info['customers'] is List;
  final customers = <String, String>{'': 'Müşterisiz'};
  for (final c in (info['customers'] as List? ?? const [])) {
    customers[c['id'].toString()] = c['name'].toString();
  }
  var customerId = (info['customer_id'] ?? '').toString();
  if (!customers.containsKey(customerId)) customerId = '';
  var customerOpen = false;
  final hasPassword = info['has_password'] == true;
  var clearPassword = false;
  var hidden = true;
  var groupOpen = false;
  var busy = false;
  var error = '';

  gFFI.dialogManager.show((setState, close, context) {
    submit() async {
      if (busy) return;
      setState(() {
        busy = true;
        error = '';
      });
      try {
        final resp = await http.post(await _panelUri('/api/device-props'),
            headers: _jsonHeaders(),
            body: jsonEncode({
              'id': id,
              'alias': alias.text,
              'group_id': groupId,
              if (hasCustomers) 'customer_id': customerId,
              'note': note.text,
              'password': clearPassword ? '' : password.text,
              'clear_password': clearPassword,
            }));
        if (resp.statusCode != 200) throw 'HTTP ${resp.statusCode}';
        final json = jsonDecode(decode_http_response(resp));
        if (json['error'] != null) throw json['error'].toString();
      } catch (e) {
        setState(() {
          busy = false;
          error = 'Kaydedilemedi: $e';
        });
        return;
      }
      close();
      showToast(translate('Successful'));
      gFFI.groupModel.pull();
    }

    InputDecoration box(String label, {String? hint, Widget? suffix}) =>
        InputDecoration(
          labelText: label,
          hintText: hint,
          floatingLabelBehavior: FloatingLabelBehavior.always,
          isDense: true,
          border: const OutlineInputBorder(),
          suffixIcon: suffix,
        );

    return CustomAlertDialog(
      title: const Text('Özellikler'),
      contentBoxConstraints: const BoxConstraints(maxWidth: 520),
      content: SizedBox(
        width: 520,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 6),
            Row(children: [
              Expanded(
                child: TextField(
                  controller: TextEditingController(text: id),
                  readOnly: true,
                  decoration: box('Kimlik (ID)'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: TextField(
                  controller: password,
                  enabled: !clearPassword,
                  obscureText: hidden,
                  enableSuggestions: false,
                  autocorrect: false,
                  maxLength: 128,
                  decoration: box('Parola',
                          hint: hasPassword ? '•••••••• (kayıtlı)' : null,
                          suffix: IconButton(
                            tooltip: hidden ? 'Yazılanı göster' : 'Gizle',
                            icon: Icon(
                                hidden
                                    ? Icons.visibility_off
                                    : Icons.visibility,
                                size: 18),
                            onPressed: () => setState(() => hidden = !hidden),
                          ))
                      .copyWith(counterText: ''),
                ),
              ),
            ]),
            if (hasPassword)
              Align(
                alignment: Alignment.centerRight,
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Checkbox(
                    value: clearPassword,
                    onChanged: (v) =>
                        setState(() => clearPassword = v == true),
                  ),
                  const Text('Kayıtlı parolayı sil'),
                ]),
              ),
            const SizedBox(height: 14),
            Row(children: [
              Expanded(
                child: TextField(
                  controller: alias,
                  maxLength: 100,
                  decoration: box('Rumuz').copyWith(counterText: ''),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: InkWell(
                  onTap: () => setState(() => groupOpen = !groupOpen),
                  child: InputDecorator(
                    decoration: box('Grup',
                        suffix: Icon(
                            groupOpen
                                ? Icons.arrow_drop_up
                                : Icons.arrow_drop_down)),
                    child: Text(groups[groupId] ?? 'Grupsuz',
                        overflow: TextOverflow.ellipsis),
                  ),
                ),
              ),
            ]),
            // Açılır menü yerine pencerenin içinde liste (üstte yanlış yerde açılıyordu).
            if (groupOpen)
              Container(
                margin: const EdgeInsets.only(top: 6),
                constraints: const BoxConstraints(maxHeight: 170),
                decoration: BoxDecoration(
                  border: Border.all(color: Theme.of(context).dividerColor),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: ListView(
                  shrinkWrap: true,
                  children: groups.entries
                      .map((g) => ListTile(
                            dense: true,
                            selected: g.key == groupId,
                            title:
                                Text(g.value, overflow: TextOverflow.ellipsis),
                            onTap: () => setState(() {
                              groupId = g.key;
                              groupOpen = false;
                            }),
                          ))
                      .toList(),
                ),
              ),
            if (hasCustomers) ...[
              const SizedBox(height: 14),
              InkWell(
                onTap: () => setState(() => customerOpen = !customerOpen),
                child: InputDecorator(
                  decoration: box('Müşteri',
                      suffix: Icon(customerOpen
                          ? Icons.arrow_drop_up
                          : Icons.arrow_drop_down)),
                  child: Text(customers[customerId] ?? 'Müşterisiz',
                      overflow: TextOverflow.ellipsis),
                ),
              ),
              if (customerOpen)
                Container(
                  margin: const EdgeInsets.only(top: 6),
                  constraints: const BoxConstraints(maxHeight: 170),
                  decoration: BoxDecoration(
                    border: Border.all(color: Theme.of(context).dividerColor),
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: ListView(
                    shrinkWrap: true,
                    children: customers.entries
                        .map((c) => ListTile(
                              dense: true,
                              selected: c.key == customerId,
                              title: Text(c.value,
                                  overflow: TextOverflow.ellipsis),
                              onTap: () => setState(() {
                                customerId = c.key;
                                customerOpen = false;
                              }),
                            ))
                        .toList(),
                  ),
                ),
            ],
            const SizedBox(height: 14),
            TextField(
              controller: note,
              minLines: 4,
              maxLines: 6,
              maxLength: 300,
              decoration: box('Açıklama'),
            ),
            const SizedBox(height: 4),
            Text(
              'Bu alanlar ortaktır ve tüm destek personeli tarafından kullanılır. '
              'Parola kayıtlıysa bu cihaza parola sorulmadan bağlanılır.',
              style: TextStyle(fontSize: 12, color: Theme.of(context).hintColor),
            ),
            if (error.isNotEmpty)
              Text(error, style: const TextStyle(color: Colors.red))
                  .paddingOnly(top: 6),
            if (busy) const LinearProgressIndicator().paddingOnly(top: 8),
          ],
        ),
      ),
      actions: [
        dialogButton('Cancel', onPressed: close, isOutline: true),
        dialogButton('OK', onPressed: submit),
      ],
      // Açıklama alanında Enter yeni satır açabilsin diye onSubmit verilmez.
      onCancel: close,
    );
  });
}
