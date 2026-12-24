/// Programmatic Admin Console Groups & Handler Registry (`AdminRegistry.group()` / `AdminRegistry.register()`).
library;

import 'dart:async';
import '../compiler/analyzer.dart';
import '../http/request.dart';

typedef AdminHandler = FutureOr<dynamic> Function(Map<String, dynamic> args, LynRequest request);

class AdminGroupDef {
  final String name;
  final String label;
  final String icon;
  final String description;
  final int order;

  const AdminGroupDef({
    required this.name,
    String? label,
    this.icon = '',
    this.description = '',
    this.order = 100,
  }) : label = label ?? name;

  Map<String, dynamic> toMap() => {
        'name': name,
        'label': label,
        'icon': icon,
        'description': description,
        'order': order,
      };
}

class RegisteredAdminItem {
  final String id;
  final String name;
  final AdminAnn meta;
  final AdminHandler handler;
  final List<ParamDef> params;

  const RegisteredAdminItem({
    required this.id,
    required this.name,
    required this.meta,
    required this.handler,
    this.params = const [],
  });
}

class AdminRegistry {
  static final Map<String, AdminGroupDef> _groups = {};
  static final Map<String, RegisteredAdminItem> _items = {};

  static void group(
    String name, {
    String? label,
    String icon = '',
    String description = '',
    int order = 100,
  }) {
    _groups[name] = AdminGroupDef(
      name: name,
      label: label ?? name,
      icon: icon,
      description: description,
      order: order,
    );
  }

  static void register(
    String id,
    AdminHandler handler, {
    String group = 'General',
    String? label,
    String view = 'auto',
    String description = '',
    String ability = '',
    String icon = '',
    int order = 100,
    bool confirm = false,
    String confirmMessage = '',
    List<String> columns = const [],
    List<String> sampleHeaders = const [],
    String submitLabel = 'Run',
    bool exportCsv = true,
    String doc = '',
    List<ParamDef> params = const [],
    Map<String, Map<String, dynamic>> fields = const {},
    bool danger = false,
    bool? autoLoad,
    int? groupOrder,
  }) {
    _items[id] = RegisteredAdminItem(
      id: id,
      name: id,
      meta: AdminAnn(
        group: group,
        label: label ?? '',
        view: view,
        description: description,
        ability: ability,
        icon: icon,
        order: order,
        confirm: confirm,
        confirmMessage: confirmMessage,
        columns: columns,
        sampleHeaders: sampleHeaders,
        submitLabel: submitLabel,
        exportCsv: exportCsv,
        doc: doc,
        fields: fields,
        danger: danger,
        autoLoad: autoLoad,
        groupOrder: groupOrder,
      ),
      handler: handler,
      params: params,
    );
  }

  static Map<String, AdminGroupDef> get groups => Map.unmodifiable(_groups);
  static Map<String, RegisteredAdminItem> get items => Map.unmodifiable(_items);

  static void reset() {
    _groups.clear();
    _items.clear();
  }
}
