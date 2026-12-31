import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/update/update_service.dart';

/// Fake network: answers by URL, records every URL asked.
class _Fake implements HttpClientAdapter {
  _Fake(this.routes);
  final Map<String, Object> routes; // url prefix -> json body, or int status
  final asked = <String>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions o,
    Stream<Uint8List>? s,
    Future<void>? c,
  ) async {
    final url = o.uri.toString();
    asked.add(url);
    for (final e in routes.entries) {
      if (!url.startsWith(e.key)) continue;
      final v = e.value;
      if (v is int) return ResponseBody.fromString('{}', v);
      return ResponseBody.fromString(
        jsonEncode(v),
        200,
        headers: {
          Headers.contentTypeHeader: ['application/json'],
        },
      );
    }
    throw DioException(
      requestOptions: o,
      type: DioExceptionType.connectionError,
    );
  }

  @override
  void close({bool force = false}) {}
}

UpdateService _svc(_Fake f) => UpdateService(dio: Dio()..httpClientAdapter = f);

void main() {
  test('repository link comes from the AnimePlex admin feed only', () async {
    final f = _Fake({});
    final service = _svc(f);
    expect(await service.repositoryUrl(), UpdateService.fallbackRepositoryUrl);
    expect(f.asked, hasLength(1));
    expect(Uri.parse(f.asked.single).path, endsWith('/animeplex_update_config'));
    expect(Uri.parse(f.asked.single).host, isNot('api.github.com'));
    expect(Uri.parse(f.asked.single).host, isNot('codeberg.org'));
  });
}
