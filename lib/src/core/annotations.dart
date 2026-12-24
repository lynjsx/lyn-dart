/// Declarative Dart annotations for .lynd components, endpoints, RPCs, RBAC, Admin, and Microservices.
library;

class Route {
  final String path;
  final List<String> methods;

  const Route(this.path, {this.methods = const ['GET']});
}

class Auth {
  final String? ability;

  const Auth([this.ability]);
}

class RateLimit {
  final int max;
  final int perSeconds;
  final String? by;

  const RateLimit({this.max = 60, this.perSeconds = 60, this.by});
}

class Middleware {
  final Type middlewareType;

  const Middleware(this.middlewareType);
}

class Permission {
  final String key;
  final String label;
  final String group;
  final String description;
  final String fallback;
  final bool enforce;

  const Permission(
    this.key, {
    this.label = '',
    this.group = '',
    this.description = '',
    this.fallback = '',
    this.enforce = true,
  });
}

class Service {
  final String name;

  const Service(this.name);
}

class Admin {
  final String group;
  final String label;
  final String view;
  final String description;
  final String ability;
  final String icon;
  final int order;
  final bool confirm;
  final String confirmMessage;
  final bool hidden;
  final List<String> columns;
  final List<String> sampleHeaders;
  final String submitLabel;
  final bool exportCsv;
  final String doc;

  /// For what deletes or can't be undone: a red button, and a question first. With `view: 'auto'` the name tells.
  final bool danger;

  /// Whether it runs when its tab opens. By default what only reads, and needs no value first.
  final bool? autoLoad;

  /// The place of its tab, when `AdminRegistry.group()` says nothing.
  final int? groupOrder;

  const Admin({
    this.group = 'General',
    this.label = '',
    this.view = 'auto',
    this.description = '',
    this.ability = '',
    this.icon = '',
    this.order = 100,
    this.confirm = false,
    this.confirmMessage = '',
    this.hidden = false,
    this.columns = const [],
    this.sampleHeaders = const [],
    this.submitLabel = 'Run',
    this.exportCsv = true,
    this.doc = '',
    this.danger = false,
    this.autoLoad,
    this.groupOrder,
  });
}

class AdminField {
  final String name;
  final String label;
  final String type;
  final String placeholder;
  final String help;
  final bool required;
  final List<String> options;
  final dynamic defaultValue;

  /// Of a number or a date.
  final Object? min;
  final Object? max;
  final Object? step;

  /// The height of a textarea.
  final int rows;

  const AdminField(
    this.name, {
    this.label = '',
    this.type = 'text',
    this.placeholder = '',
    this.help = '',
    this.required = false,
    this.options = const [],
    this.defaultValue,
    this.min,
    this.max,
    this.step,
    this.rows = 3,
  });
}
