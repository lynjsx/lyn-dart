/// Main test entrypoint for lyn-dart (zero external test package dependencies).
import 'dart:io';
import 'admin_contract_test.dart';
import 'admin_rbac_test.dart';
import 'alignment_test.dart';
import 'app_tools_test.dart';
import 'batteries_e2e_test.dart';
import 'batteries_test.dart';
import 'broken_files_test.dart';
import 'cli_test.dart';
import 'compiler_test.dart';
import 'docs_test.dart';
import 'dart_in_browser_test.dart';
import 'edge_cases_test.dart';
import 'env_file_test.dart';
import 'error_details_test.dart';
import 'first_install_test.dart';
import 'flow_test.dart';
import 'hardening_test.dart';
import 'headers_test.dart';
import 'lsp_host_check_test.dart';
import 'local_visitor_test.dart';
import 'page_test.dart';
import 'profiler_test.dart';
import 'project_config_test.dart';
import 'harness.dart';
import 'request_work_test.dart';
import 'shared_pages_test.dart';
import 'source_extension_test.dart';
import 'sql_columns_test.dart';
import 'studio_activity_test.dart';
import 'studio_runs_test.dart';
import 'studio_test.dart';
import 'studio_ui_test.dart';
import 'server_fixes_test.dart';

Future<void> main() async {
  registerCompilerTests();
  registerCliTests();
  registerFlowTests();
  registerFirstInstallTests();
  registerPageTests();
  registerDartInBrowserTests();
  registerHardeningTests();
  registerAdminRbacTests();
  registerBatteriesAndE2eTests();
  registerServerFixesTests();
  registerAlignmentTests();
  registerAppToolsTests();
  registerEnvFileTests();
  registerDocsTests();
  registerLspHostCheckTests();
  registerLocalVisitorTests();
  registerProjectConfigTests();
  registerStudioTests();
  registerAdminContractTests();
  registerProfilerTests();
  registerStudioUiTests();
  registerSharedPagesTests();
  registerStudioRunsTests();
  registerSqlColumnsTests();
  registerStudioActivityTests();
  registerEdgeCaseTests();
  registerErrorDetailsTests();
  registerBrokenFilesTests();
  registerHeaderTests();
  registerSourceExtensionTests();
  registerBatteriesTests();
  registerRequestWorkTests();

  final sw = Stopwatch()..start();
  final (passed, failed) = await runRegisteredTests();
  sw.stop();

  final total = passed + failed;
  print('');
  print('lyn-dart test suite: $passed/$total passed in ${sw.elapsedMilliseconds}ms');
  if (failed > 0) {
    print('$failed test(s) failed.');
    exit(1);
  }
  print('ALL TESTS PASSED!');
}
