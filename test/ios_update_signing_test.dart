import 'package:flutter_test/flutter_test.dart';
import 'package:promax/core/utils/ios_update_signing.dart';
import 'package:promax/core/utils/update_checker.dart';

void main() {
  const name = 'ProMax-ios-unsigned.ipa';
  const tag = 'v1.3.1+4125';
  const url =
      'https://github.com/stillemptyNOW/ProMax/releases/download/v1.3.1%2B4125/$name';
  final digest = 'a' * 64;
  bool allowed(String source, String hash) => IosUpdateSigning.trusted(
    UpdateAsset(name: name, url: source, size: 1024, sha256: hash),
    tag,
  );

  test('only the exact release IPA with a digest can be signed', () {
    expect(allowed(url, digest), isTrue);
    expect(allowed(url, ''), isFalse);
    expect(allowed(url, 'g' * 64), isFalse);
    expect(allowed(url.replaceAll('github.com', 'example.test'), digest), isFalse);
    expect(allowed(url.replaceAll('4125', '4000'), digest), isFalse);
    expect(allowed(url.replaceAll('https:', 'http:'), digest), isFalse);
    expect(allowed('$url?redirect=1', digest), isFalse);
    expect(allowed(url.replaceAll('ProMax/', 'other/'), digest), isFalse);
  });
}
