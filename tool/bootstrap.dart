// Run before pub get. This entry point only imports Dart SDK libraries.
import 'dart:io';

const upstream = 'third_party/flutter_scene';
const package = 'packages/scene_3d';
const patch = 'patches/scene_3d.patch';

String run(String program, List<String> args, {String? cwd}) {
  final result = Process.runSync(program, args, workingDirectory: cwd);
  if (result.exitCode != 0) {
    throw ProcessException(program, args, result.stderr, result.exitCode);
  }
  return (result.stdout as String).trim();
}

void main() {
  Directory.current = File.fromUri(Platform.script).parent.parent;
  final revision = run('git', ['ls-files', '--stage', upstream]).split(' ')[1];
  run('git', ['submodule', 'update', '--init', '--depth', '1', '--', upstream]);
  if (run('git', ['rev-parse', 'HEAD'], cwd: upstream) != revision) {
    throw StateError('Expected flutter_scene at $revision');
  }

  // Match existing checkouts and keep local edits when the pin changes.
  final digest = run('shasum', ['-a', '256', patch]).split(' ').first;
  final stamp = '$revision\n$digest\n';
  final marker = File('$package/.zero_scene');
  if (Directory(package).existsSync()) {
    if (!marker.existsSync() || marker.readAsStringSync() != stamp) {
      stderr.writeln('Move $package aside and rerun bootstrap to refresh it.');
      exitCode = 1;
      return;
    }
    print('$package already prepared from $revision');
    return;
  }

  // Stage on the same volume so a failed extraction never leaves half a package.
  final tmp = Directory('packages').createTempSync('.scene_3d-').absolute;
  try {
    final archive = '${tmp.path}/scene_3d.tar';
    run('git', [
      'archive',
      '--format=tar',
      '--output=$archive',
      revision,
      package,
    ], cwd: upstream);
    run('tar', ['-xf', archive], cwd: tmp.path);
    // Keep git apply rooted in the scratch tree, outside the parent index.
    run('git', ['init', '--quiet'], cwd: tmp.path);
    run('git', [
      'apply',
      '--whitespace=error',
      File(patch).absolute.path,
    ], cwd: tmp.path);
    File('${tmp.path}/${marker.path}').writeAsStringSync(stamp);
    Directory('${tmp.path}/$package').renameSync(package);
    print('Prepared $package from flutter_scene $revision');
  } finally {
    tmp.deleteSync(recursive: true);
  }
}
