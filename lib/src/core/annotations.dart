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

  const AdminField(
    this.name, {
    this.label = '',
    this.type = 'text',
    this.placeholder = '',
    this.help = '',
    this.required = false,
    this.options = const [],
    this.defaultValue,
  });
}
