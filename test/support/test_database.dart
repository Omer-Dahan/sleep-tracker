import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sheket/data/night_repository.dart';
import 'package:sqflite/sqflite.dart';

/// A [SheketDatabase] file that belongs to exactly one test, under the
/// system temp directory, so parallel test-file isolates (and repeated
/// runs) never collide on the same `sheket.db`.
///
/// Call [TestDatabase.open] in `setUp` and [dispose] in `tearDown`. It is
/// the only way tests should obtain a database path, so none can fall
/// back to the shared production file.
class TestDatabase {
  TestDatabase._(this.path);

  final String path;

  static int _counter = 0;

  /// Opens a fresh file unique to [testFile] (the calling test file's own
  /// name) and points [SheketDatabase] at it.
  static Future<TestDatabase> open(String testFile) async {
    final path = p.join(
      Directory.systemTemp.path,
      'sheket_test_${p.basenameWithoutExtension(testFile)}_${pid}_${_counter++}.db',
    );
    final db = TestDatabase._(path);
    if (await File(path).exists()) await File(path).delete();
    SheketDatabase.forget();
    SheketDatabase.opener = db.opener;
    return db;
  }

  /// The opener for [path]. Tests that need to wrap it (for example to
  /// count opens) read this instead of hardcoding [SheketDatabase.openerAtPath].
  Future<Database> Function() get opener => SheketDatabase.openerAtPath(path);

  /// Closes the shared handle, restores the production opener, and
  /// deletes the file.
  Future<void> dispose() async {
    await (await SheketDatabase.open()).close();
    SheketDatabase.forget();
    SheketDatabase.opener = SheketDatabase.defaultOpener;
    if (await File(path).exists()) await File(path).delete();
  }
}
