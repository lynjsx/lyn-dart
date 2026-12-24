/// Full-stack reactive web framework for Dart (.lynd) — zero external dependencies.
library lyn_dart;

// Config & Core
export 'src/config/env.dart';
export 'src/core/annotations.dart' hide Auth;
export 'src/core/context.dart';
export 'src/core/crypto.dart';
export 'src/core/error_log.dart';
export 'src/core/errors.dart';
export 'src/core/json_util.dart';
export 'src/core/page.dart';

// Compiler
export 'src/compiler/analyzer.dart';
export 'src/compiler/component_compiler.dart';
export 'src/compiler/dart_emitter.dart';
export 'src/compiler/dart_to_js.dart';
export 'src/compiler/file_compiler.dart';
export 'src/compiler/jsx_ast.dart';
export 'src/compiler/jsx_parser.dart';

// Server Runtime
export 'src/runtime/argument_types.dart';
export 'src/runtime/browser_runtime.dart';
export 'src/runtime/component_context.dart';
export 'src/runtime/html.dart';
export 'src/runtime/lyn_base.dart';
export 'src/runtime/lyn_node.dart';
export 'src/runtime/server_registry.dart';
export 'src/runtime/source_map.dart';
export 'src/runtime/zindex.dart';

// HTTP, Routing & Security
export 'src/http/app.dart';
export 'src/http/cors.dart';
export 'src/http/local_visitor.dart';
export 'src/http/middleware.dart';
export 'src/http/outbound.dart';
export 'src/http/request.dart';
export 'src/http/response.dart';
export 'src/http/router.dart';
export 'src/http/security_headers.dart';
export 'src/http/uploaded_file.dart';

// Auth, OAuth 2.0 PKCE, RBAC & Validation
export 'src/auth/auth.dart';
export 'src/auth/oauth.dart';
export 'src/auth/permissions.dart';
export 'src/auth/rate_limiter.dart';
export 'src/auth/session.dart';
export 'src/auth/token_revocations.dart';
export 'src/validation/validator.dart';

// Full-Stack Batteries
export 'src/cache/cache.dart';
export 'src/db/db.dart';
export 'src/db/model.dart';
export 'src/db/query.dart';
export 'src/db/schema.dart';
export 'src/db/sqlite_ffi.dart';
export 'src/events/events.dart';
export 'src/live/live.dart';
export 'src/mail/mail.dart';
export 'src/queue/queue.dart';
export 'src/schedule/schedule.dart';
export 'src/service/mesh.dart';
export 'src/storage/storage.dart';

// Dev Tools, Studio, Admin Console, UI Kit, LSP, Testing & Integration
export 'src/admin/admin_access.dart';
export 'src/admin/admin_panel.dart';
export 'src/admin/admin_registry.dart';
export 'src/dev/error_page.dart';
export 'src/dev/hmr.dart';
export 'src/dev/profiler.dart';
export 'src/dev/studio.dart';
export 'src/integration/shelf_adapter.dart';
export 'src/lsp/lsp_server.dart';
export 'src/cli/app_build.dart';
export 'src/cli/app_tasks.dart';
export 'src/project.dart';
export 'src/worker.dart';
export 'src/testing/app_tester.dart';
export 'src/testing/browser_session.dart';
export 'src/ui/uikit.dart';
export 'src/version.dart';
