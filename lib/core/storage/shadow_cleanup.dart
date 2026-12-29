import 'package:shared_preferences/shared_preferences.dart';

Future<void> removeTraining(Iterable<int> files, {int? folder}) async {
  final paired = {for (final id in files) 'shadow.media.words.$id'};
  final endings = {
    for (final id in files) '.lesson.$id',
    if (folder != null) '.folder.$folder',
  };
  final prefs = await SharedPreferences.getInstance();
  for (final key in prefs.getKeys().toList()) {
    if (paired.contains(key) ||
        (key.startsWith('shadow.') && endings.any(key.endsWith))) {
      await prefs.remove(key);
    }
  }
}
