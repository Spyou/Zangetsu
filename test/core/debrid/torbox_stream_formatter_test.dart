import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/debrid/torbox_stream_formatter.dart';
import 'package:watch_app/core/stremio/stremio_link_session.dart';
import 'package:watch_app/core/stremio/stremio_ref.dart';
import 'package:zangetsu_source_bridge/stremio.dart';

const _choice = StremioLinkChoice(
  installationId: 'fixture',
  ref: StremioRef(installationId: 'fixture', type: 'movie', itemId: 'tt1'),
  label: 'Original addon label',
  stream: StremioStream(
    kind: StremioStreamKind.torrent,
    name: 'Original name',
    description: 'English audio\nIndexer: Fixture Indexer',
    fileName: 'Folder/Example.Film.2024.2160p.BluRay.REMUX.DV.HDR10+.10bit.HEVC.Atmos.TrueHD.7.1-TEAM.mkv',
    videoSize: 2147483648,
  ),
);

void main() {
  const engine = TorboxStreamTemplateEngine();
  const formatter = TorboxStreamFormatter();
  const values = <String, Object?>{
    'stream.title': 'a mIXED title',
    'stream.size': 1610612736,
    'stream.year': 2024,
    'stream.resolution': '2160p',
    'stream.visualTags': ['DV', 'HDR10+', ''],
    'stream.duration': 3720,
    'service.cached': true,
    'service.name': 'TorBox',
    'addon.name': '',
  };

  test('interpolates fields and nested conditionals', () {
    expect(engine.render('{stream.title}', values), 'a mIXED title');
    expect(
      engine.render('{addon.name::exists["exists"||"missing"]}', values),
      'missing',
    );
    expect(
      engine.render(
        r'''{service.cached::istrue["{stream.year::>=2024['{stream.resolution}'||'old']}"||"miss"]}''',
        values,
      ),
      '2160p',
    );
    expect(
      engine.render('{service.cached::isfalse["miss"||"hit"]}', values),
      'hit',
    );
    expect(
      engine.render('{stream.title::exists::isfalse["no"||"yes"]}', values),
      'yes',
    );
  });

  test(
    'evaluates comparisons and logical combinations with AND precedence',
    () {
      expect(
        engine.render(
          '{service.name::=torbox::and::stream.year::>2020["yes"||"no"]}',
          values,
        ),
        'yes',
      );
      expect(
        engine.render(
          '{service.cached::istrue::or::stream.year::<2000::and::addon.name::exists["yes"||"no"]}',
          values,
        ),
        'yes',
      );
      expect(
        engine.render('{stream.visualTags::~=hdr10["yes"||"no"]}', values),
        'yes',
      );
      expect(
        engine.render(
          '{stream.title::~MIXED::and::stream.year::<=2024["yes"||"no"]}',
          values,
        ),
        'yes',
      );
      expect(
        engine.render(
          '{stream.year::>2030::or::addon.name::exists["yes"||"no"]}',
          values,
        ),
        'no',
      );
    },
  );

  test('chains text, size, time, join, and replace transforms', () {
    expect(engine.render('{stream.title::title}', values), 'A Mixed Title');
    expect(
      engine.render('{stream.title::upper::lower}', values),
      'a mixed title',
    );
    expect(
      engine.render(
        "{stream.title::lower::replace('mixed', 'new, improved')::upper}",
        values,
      ),
      'A NEW, IMPROVED TITLE',
    );
    expect(
      engine.render("{stream.visualTags::join(' | ')}", values),
      'DV | HDR10+',
    );
    expect(
      engine.render("{stream.visualTags::join('::')}", values),
      'DV::HDR10+',
    );
    expect(engine.render('{stream.size::bytes}', values), '1.5 GB');
    expect(engine.render('{stream.duration::time}', values), '1h 2m');
  });

  test('preserves unclosed placeholders and handles malformed operations', () {
    expect(
      engine.render('Good {stream.year} {stream.title', values),
      'Good 2024 {stream.title',
    );
    expect(
      engine.render(r'{stream.year::exists["unclosed]}', values),
      r'{stream.year::exists["unclosed]}',
    );
    expect(
      engine.render("{stream.title::replace('x')}", values),
      values['stream.title'],
    );
    expect(engine.render('{bogus::bytes}', values), '');
  });

  test('extracts stream facts and renders the presets', () {
    final fields = formatter.valuesFor(
      _choice,
      addonName: 'Fixture',
      cached: true,
    );
    expect(fields, containsPair('stream.title', 'Example Film'));
    expect(fields, containsPair('stream.year', 2024));
    expect(fields, containsPair('stream.resolution', '2160p'));
    expect(fields, containsPair('stream.quality', 'BluRay REMUX'));
    expect(fields, containsPair('stream.encode', 'HEVC'));
    expect(
      fields,
      containsPair('stream.visualTags', ['DV', 'HDR10+', '10bit']),
    );
    expect(fields, containsPair('stream.audioTags', ['Atmos', 'TrueHD']));
    expect(fields, containsPair('stream.audioChannels', ['7.1']));
    expect(fields, containsPair('stream.languages', ['English']));
    expect(fields, containsPair('stream.releaseGroup', 'TEAM'));
    expect(fields, containsPair('stream.indexer', 'Fixture Indexer'));
    expect(fields, containsPair('stream.size', 2147483648));
    expect(fields, containsPair('stream.type', 'Debrid'));
    final result = formatter.formatChoice(
      _choice,
      addonName: 'Fixture',
      cached: true,
      nameTemplate: TorboxStreamFormatter.compactNameTemplate,
      descriptionTemplate: TorboxStreamFormatter.detailedDescriptionTemplate,
    );
    expect(result.title, '2160p TB Instant');
    expect(result.description!.split('\n'), [
      'BluRay REMUX',
      'DV | HDR10+ | 10bit',
      'HEVC',
      'Atmos | TrueHD 7.1',
      '2 GB',
      'TEAM',
      'Fixture Indexer',
      'Example.Film.2024.2160p.BluRay.REMUX.DV.HDR10+.10bit.HEVC.Atmos.TrueHD.7.1-TEAM.mkv',
    ]);
  });

  test('blank and empty rendered values fall back independently', () {
    final result = formatter.formatChoice(
      _choice,
      addonName: 'Fixture',
      cached: false,
      nameTemplate: TorboxStreamFormatter.defaultNameTemplate,
      descriptionTemplate: '{unknown.field}',
    );
    expect(result, (title: null, description: null));
    expect(
      formatter.valuesFor(_choice, addonName: 'Fixture', cached: false),
      containsPair('stream.type', 'p2p'),
    );
  });
}
