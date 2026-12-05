import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:promax/core/plugins/plugin_manifest.dart';
import 'package:promax/core/plugins/plugin_models.dart';
import 'package:promax/core/plugins/plugin_package.dart';
import 'package:promax/core/plugins/plugin_signing.dart';

void main() {
  test('decodes a valid .pmx package', () {
    final package = PluginPackage.decode(
      _pmx(
        manifest: _manifest(),
        files: {'main.js': 'export async function hello() {}'},
      ),
    );

    expect(package.manifest.id, 'dev.example.synthetic');
    expect(package.manifest.commands.single.name, '/hello');
    expect(package.manifest.commands.single.arguments.single.name, 'text');
    expect(package.manifest.commands.single.arguments.single.rest, isTrue);
    expect(package.manifest.permissions, {PluginPermission.uiNotify});
    expect(package.files, contains('main.js'));
  });

  test('accepts both plugin filename extensions', () {
    expect(PluginPackage.supportsFilename('hello.pmx'), isTrue);
    expect(PluginPackage.supportsFilename('hello.KINET'), isTrue);
    expect(PluginPackage.supportsFilename('hello.kinet.zip'), isFalse);
  });

  test('verifies a Komet signature and rejects changed JavaScript', () async {
    final manifest = _manifest();
    final sources = {
      'main.js': "import { ui } from 'komet:api'; export async function hello() { await ui.notify('hello'); }",
    };
    final package = PluginPackage.decode(
      _pmx(manifest: manifest, files: sources),
    );
    final payload = utf8.decode(
      PluginSigning.payload(package.manifest, package.files),
    );
    final algorithm = Ed25519();
    final key = await algorithm.newKeyPairFromSeed(Uint8List(32));
    final signature = await algorithm.sign(
      utf8.encode(payload.replaceFirst(
        'promax-plugin-signature-v1',
        'komet-plugin-signature-v1',
      )),
      keyPair: key,
    );
    manifest['signature'] = {
      'algorithm': 'ed25519',
      'publicKey': base64Encode((await key.extractPublicKey()).bytes),
      'value': base64Encode(signature.bytes),
    };
    final signed = await PluginPackage.preview(
      _pmx(manifest: manifest, files: sources),
    );
    expect(signed.signatureStatus, PluginSignatureStatus.verified);
    await expectLater(
      PluginPackage.preview(_pmx(manifest: manifest, files: {'main.js': ''})),
      throwsFormatException,
    );
  });

  test('rejects unknown permissions', () {
    final manifest = _manifest()..['permissions'] = ['system.raw'];

    expect(
      () => PluginPackage.decode(
        _pmx(manifest: manifest, files: {'main.js': ''}),
      ),
      throwsFormatException,
    );
  });

  test('rejects a newer API version', () {
    final manifest = _manifest()..['apiVersion'] = kPluginApiVersion + 1;

    expect(
      () => PluginPackage.decode(
        _pmx(manifest: manifest, files: {'main.js': ''}),
      ),
      throwsFormatException,
    );
  });

  test('rejects archive path traversal', () {
    expect(
      () => PluginPackage.decode(
        _pmx(
          manifest: _manifest(),
          files: {'main.js': '', '../escape.js': ''},
        ),
      ),
      throwsFormatException,
    );
  });

  test('rejects unsupported package files', () {
    expect(
      () => PluginPackage.decode(
        _pmx(
          manifest: _manifest(),
          files: {'main.js': '', 'payload.bin': 'synthetic'},
        ),
      ),
      throwsFormatException,
    );
  });

  test('rejects a missing entry module', () {
    expect(
      () => PluginPackage.decode(
        _pmx(manifest: _manifest(), files: {'other.js': ''}),
      ),
      throwsFormatException,
    );
  });
}

Map<String, dynamic> _manifest() => {
  'schemaVersion': 1,
  'id': 'dev.example.synthetic',
  'name': 'Synthetic Plugin',
  'version': '1.2.3',
  'apiVersion': 1,
  'description': 'Synthetic fixture',
  'author': 'Test Author',
  'main': 'main.js',
  'permissions': ['ui.notify'],
  'commands': [
    {
      'name': '/hello',
      'description': 'Synthetic command',
      'handler': 'hello',
      'arguments': [
        {'name': 'text', 'description': 'Synthetic text', 'rest': true},
      ],
    },
  ],
};

List<int> _pmx({
  required Map<String, dynamic> manifest,
  required Map<String, String> files,
}) {
  final archive = Archive()
    ..addFile(ArchiveFile.string('manifest.json', jsonEncode(manifest)));
  for (final entry in files.entries) {
    archive.addFile(ArchiveFile.string(entry.key, entry.value));
  }
  return ZipEncoder().encodeBytes(archive);
}
