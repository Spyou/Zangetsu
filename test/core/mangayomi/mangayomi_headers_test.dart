import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/mangayomi/mangayomi_manager.dart';
import 'package:watch_app/core/mangayomi/mangayomi_provider.dart';
import 'package:zangetsu_source_bridge/zangetsu_source_bridge.dart';

class _FakeManager extends MangayomiManager {
  _FakeManager(this.worker)
    : super(MangayomiExtensionService(Directory.systemTemp));

  final MangayomiRuntimeWorker worker;

  @override
  Future<T> run<T>(
    String sourceId,
    Future<T> Function(MangayomiRuntimeWorker worker) operation,
  ) => operation(worker);
}

class _FakeWorker extends MangayomiRuntimeWorker {
  _FakeWorker({this.headers = const {}, this.pageHeaders, this.failure})
    : super(MSource(), '', MangayomiCodeLanguage.javascript);

  final Map<String, String> headers;
  final Map<String, String>? pageHeaders;
  final Object? failure;

  @override
  Future<Map<String, String>> getHeaders(String url) async {
    if (failure case final error?) throw error;
    return headers;
  }

  @override
  Future<List<MPage>> getPageList(String url) async => [
    MPage('https://cdn.example.net/1.jpeg', headers: pageHeaders),
  ];

  @override
  Future<MPages> getPopular(int page) async => MPages(
    list: [
      MManga(name: 'A', link: '/a', imageUrl: 'https://cdn.example.net/a.jpg'),
    ],
  );

  @override
  Future<MManga> getDetail(String url) async =>
      MManga(name: 'A', link: '/a', imageUrl: 'https://cdn.example.net/a.jpg');
}

MangayomiProvider _provider(
  _FakeWorker worker, {
  Map<String, String> repoHeaders = const {},
}) {
  final provider = MangayomiProvider(
    manager: _FakeManager(worker),
    installed: InstalledMangayomiSource(
      MangayomiSource(
        repository: Uri.parse('https://repo.example.com/index.json'),
        key: 'mg:repo:0:1:1',
        id: 1,
        name: 'Manga source',
        baseUrl: Uri.parse('https://manga.example.com'),
        codeUrl: Uri.parse('https://repo.example.com/source.js'),
        version: '1',
        contentType: MangayomiContentType.manga,
        codeLanguage: MangayomiCodeLanguage.javascript,
        language: 'en',
        headers: repoHeaders,
      ),
      File('unused.js'),
    ),
  );
  addTearDown(provider.manager.dispose);
  return provider;
}

Future<Map<String, String>?> _pageHeaders(MangayomiProvider provider) async =>
    (await provider.getPages('/chapter')).single.headers;

void main() {
  const site = {'Referer': 'https://manga.example.com/'};

  test('a source with no headers sends its own site as the Referer', () async {
    expect(await _pageHeaders(_provider(_FakeWorker())), site);
  });

  test('the source headers are used as they are', () async {
    final headers = {'Referer': 'https://other.example.com/'};
    expect(
      await _pageHeaders(_provider(_FakeWorker(headers: headers))),
      headers,
    );
  });

  test('repository headers are used, and the source code wins', () async {
    expect(
      await _pageHeaders(
        _provider(
          _FakeWorker(headers: {'referer': 'code'}),
          repoHeaders: {'Referer': 'repo', 'X-Repo': '1'},
        ),
      ),
      {'X-Repo': '1', 'referer': 'code'},
    );
  });

  test('a header set on the page wins, whatever its case', () async {
    expect(
      await _pageHeaders(
        _provider(
          _FakeWorker(
            headers: {'Referer': 'source', 'X-Source': '1'},
            pageHeaders: {'referer': 'page'},
          ),
        ),
      ),
      {'X-Source': '1', 'referer': 'page'},
    );
  });

  test('pages still load when reading the headers fails', () async {
    expect(
      await _pageHeaders(_provider(_FakeWorker(failure: StateError('broken')))),
      site,
    );
  });

  test('covers carry the headers in lists and on the detail page', () async {
    final provider = _provider(_FakeWorker());
    expect((await provider.popular()).single.coverHeaders, site);
    expect((await provider.getDetail('/a')).coverHeaders, site);
  });
}
