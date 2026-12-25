import 'dart:io';

import 'package:hive_ce/hive.dart';

/// Hive in a fresh temporary folder for one test.
Future<void> setUpTestHive() async =>
    Hive.init((await Directory.systemTemp.createTemp('shaddai_hive_')).path);

Future<void> tearDownTestHive() => Hive.deleteFromDisk();
