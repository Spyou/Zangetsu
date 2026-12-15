import '../stremio/stremio_link_session.dart';

/// Renders the AIOStreams field, transform and conditional syntax supported
/// by the TorBox formatter. Values are inserted as text, never as templates.
class TorboxStreamTemplateEngine {
  const TorboxStreamTemplateEngine();

  String render(String template, Map<String, Object?> values) =>
      _render(template, values, 0);

  String _render(String text, Map<String, Object?> values, int depth) {
    if (depth >= 32) return text;
    final out = StringBuffer();
    var cursor = 0;
    while (cursor < text.length) {
      final start = text.indexOf('{', cursor);
      if (start < 0) {
        out.write(text.substring(cursor));
        break;
      }
      out.write(text.substring(cursor, start));
      final end = _outsideQuotes(
        text,
        start + 1,
      ).where((i) => text[i] == '}' || text[i] == '{').firstOrNull;
      if (end == null || text[end] == '{') {
        out.write(text.substring(start));
        break;
      }

      final expression = text.substring(start + 1, end);
      final branch = _outsideQuotes(
        expression,
        0,
        skipParentheses: true,
      ).where((i) => expression[i] == '[').firstOrNull;
      if (branch != null && expression.trimRight().endsWith(']')) {
        final parts = _split(
          expression.trimRight().substring(
            branch + 1,
            expression.trimRight().length - 1,
          ),
          '||',
        );
        final index = _condition(expression.substring(0, branch), values)
            ? 0
            : 1;
        if (index < parts.length) {
          out.write(_render(_unquote(parts[index]), values, depth + 1));
        }
      } else {
        final parts = _split(expression, '::');
        var value = values[parts.first];
        for (final op in parts.skip(1)) {
          value = _transform(value, op);
        }
        out.write(_text(value));
      }
      cursor = end + 1;
    }
    return out.toString();
  }

  bool _condition(String expression, Map<String, Object?> values) {
    // AIOStreams writes logical operators as ::and:: and ::or::.
    final groups = <List<bool>>[[]];
    final tokens = _split(
      expression,
      '::',
    ).where((token) => token.isNotEmpty).toList();
    var cursor = 0;
    while (cursor < tokens.length) {
      final field = tokens[cursor++];
      if (field == 'or') {
        groups.add([]);
        continue;
      }
      if (field == 'and') continue;
      final value = values[field];
      bool? result;
      while (cursor < tokens.length) {
        final op = tokens[cursor];
        if (_compare.firstMatch(op) case final match?) {
          result = _compareValue(
            value,
            match[0]!,
            _unquote(op.substring(match.end)),
          );
        } else if (op == 'exists') {
          result = _exists(value);
        } else if (op == 'istrue') {
          result ??= _boolean(value) == true;
        } else if (op == 'isfalse') {
          result = result == null ? _boolean(value) == false : !result;
        } else {
          break;
        }
        cursor++;
      }
      groups.last.add(
        result ??
            (_boolean(value) ?? (value is num ? value != 0 : _exists(value))),
      );
    }
    return groups.any(
      (group) => group.isNotEmpty && group.every((value) => value),
    );
  }

  static final _compare = RegExp(r'^(~=|>=|<=|=|~|>|<)');

  bool _compareValue(Object? value, String op, String target) {
    if (op == '=' || op == '~' || op == '~=') {
      final entries = value is Iterable ? value : [value];
      final wanted = target.toLowerCase();
      return entries.any((entry) {
        final candidate = _text(entry).trim().toLowerCase();
        return op == '=' ? candidate == wanted : candidate.contains(wanted);
      });
    }
    final left = _number(value);
    final right = _number(target);
    if (left == null || right == null) return false;
    return switch (op) {
      '>' => left > right,
      '>=' => left >= right,
      '<' => left < right,
      '<=' => left <= right,
      _ => false,
    };
  }

  Object? _transform(Object? value, String op) {
    switch (op) {
      case 'title':
        return _text(value).toLowerCase().replaceAllMapped(
          RegExp(r'(^|\s)(\S)'),
          (match) => '${match[1]}${match[2]!.toUpperCase()}',
        );
      case 'lower':
        return _text(value).toLowerCase();
      case 'upper':
        return _text(value).toUpperCase();
      case 'bytes':
        return _bytes(_number(value));
      case 'time':
        final seconds = _number(value)?.truncate();
        if (seconds == null || seconds < 0) return '';
        if (seconds >= 3600)
          return '${seconds ~/ 3600}h ${seconds % 3600 ~/ 60}m';
        if (seconds >= 60) return '${seconds ~/ 60}m ${seconds % 60}s';
        return '${seconds}s';
    }
    if (!op.endsWith(')')) return value;
    if (op.startsWith('join(') && value is Iterable) {
      final separator = op == 'join()'
          ? ', '
          : _unquote(_split(op.substring(5, op.length - 1), ',').first);
      return value
          .map(_text)
          .where((part) => part.trim().isNotEmpty)
          .join(separator);
    }
    if (op.startsWith('replace(')) {
      final args = _split(op.substring(8, op.length - 1), ',');
      if (args.length == 2) {
        final from = _unquote(args.first);
        if (from.isNotEmpty)
          return _text(value).replaceAll(from, _unquote(args.last));
      }
    }
    return value;
  }

  Iterable<int> _outsideQuotes(
    String text,
    int start, {
    bool skipParentheses = false,
  }) sync* {
    String? quote;
    var parentheses = 0;
    for (var i = start; i < text.length; i++) {
      final char = text[i];
      if (quote != null) {
        if (char == r'\') {
          i++;
        } else if (char == quote) {
          quote = null;
        }
      } else if (char == '"' || char == "'") {
        quote = char;
      } else if (skipParentheses && char == '(') {
        parentheses++;
      } else if (skipParentheses && char == ')' && parentheses > 0) {
        parentheses--;
      } else if (parentheses == 0) {
        yield i;
      }
    }
  }

  List<String> _split(String text, String delimiter) {
    final parts = <String>[];
    var start = 0;
    for (final index in _outsideQuotes(text, 0, skipParentheses: true)) {
      if (index >= start && text.startsWith(delimiter, index)) {
        parts.add(text.substring(start, index).trim());
        start = index + delimiter.length;
      }
    }
    parts.add(text.substring(start).trim());
    return parts;
  }

  static final _escapes = RegExp(r'''\\([n"'\\])''');

  String _unquote(String text) {
    final trimmed = text.trim();
    if (trimmed.length < 2) return trimmed;
    final quote = trimmed[0];
    if ((quote != '"' && quote != "'") || !trimmed.endsWith(quote))
      return trimmed;
    return trimmed
        .substring(1, trimmed.length - 1)
        .replaceAllMapped(
          _escapes,
          (match) => match[1] == 'n' ? '\n' : match[1]!,
        );
  }

  bool _exists(Object? value) => switch (value) {
    null => false,
    String text => text.trim().isNotEmpty,
    Iterable items => items.isNotEmpty,
    _ => true,
  };

  bool? _boolean(Object? value) => switch (_text(value).toLowerCase()) {
    'true' => true,
    'false' => false,
    _ => null,
  };

  double? _number(Object? value) {
    final number = value is num
        ? value.toDouble()
        : double.tryParse(_text(value));
    return number?.isFinite == true ? number : null;
  }

  String _text(Object? value) => switch (value) {
    null => '',
    Iterable items =>
      items.map(_text).where((item) => item.trim().isNotEmpty).join(', '),
    _ => value.toString(),
  };

  String _bytes(double? value) {
    if (value == null) return '';
    const units = ['B', 'KB', 'MB', 'GB', 'TB'];
    var size = value;
    var unit = 0;
    while (size.abs() >= 1024 && unit < units.length - 1) {
      size /= 1024;
      unit++;
    }
    final rounded = unit == 0 || size.abs() >= 10
        ? size.truncateToDouble()
        : double.parse(size.toStringAsFixed(1));
    return '${rounded.toStringAsFixed(rounded == rounded.truncateToDouble() ? 0 : 1)} ${units[unit]}';
  }
}

typedef TorboxFormattedStream = ({String? title, String? description});

class TorboxStreamFormatter {
  const TorboxStreamFormatter();

  static const _engine = TorboxStreamTemplateEngine();
  static const defaultNameTemplate = '';
  static const compactNameTemplate =
      '{stream.resolution::exists["{stream.resolution} "||""]}{service.shortName} Instant';
  static const detailedDescriptionTemplate = """
{stream.quality}
{stream.visualTags::join(' | ')}
{stream.encode}
{stream.audioTags::join(' | ')} {stream.audioChannels::join(' | ')}
{stream.size::bytes}
{stream.releaseGroup}
{stream.indexer}
{stream.filename}""";

  static const samplePreviewValues = <String, Object?>{
    'stream.title': 'Example Film',
    'stream.year': 2024,
    'stream.resolution': '2160p',
    'stream.quality': 'BluRay REMUX',
    'stream.visualTags': ['DV', 'HDR10+', '10bit'],
    'stream.encode': 'HEVC',
    'stream.audioTags': ['Atmos', 'TrueHD'],
    'stream.audioChannels': ['7.1'],
    'stream.languages': ['English'],
    'stream.size': 64 * 1024 * 1024 * 1024,
    'stream.releaseGroup': 'EXAMPLE',
    'stream.indexer': 'Example Indexer',
    'stream.filename':
        'Example.Film.2024.2160p.BluRay.REMUX.DV.HEVC-EXAMPLE.mkv',
    'stream.type': 'Debrid',
    'service.cached': true,
    'service.shortName': 'TB',
    'service.name': 'TorBox',
    'addon.name': 'Example Addon',
  };

  TorboxFormattedStream formatChoice(
    StremioLinkChoice choice, {
    required String addonName,
    required bool cached,
    required String nameTemplate,
    required String descriptionTemplate,
  }) {
    if (nameTemplate.trim().isEmpty && descriptionTemplate.trim().isEmpty) {
      return (title: null, description: null);
    }
    final values = valuesFor(choice, addonName: addonName, cached: cached);
    return (
      title: renderTemplate(nameTemplate, values, singleLine: true),
      description: renderTemplate(descriptionTemplate, values),
    );
  }

  static String? renderTemplate(
    String template,
    Map<String, Object?> values, {
    bool singleLine = false,
  }) {
    if (template.trim().isEmpty) return null;
    final rendered = _engine.render(template, values);
    final text = singleLine
        ? rendered.replaceAll(RegExp(r'\s+'), ' ').trim()
        : rendered
              .split('\n')
              .map((line) => line.trim())
              .where((line) => line.isNotEmpty)
              .join('\n');
    return text.isEmpty ? null : text;
  }

  Map<String, Object?> valuesFor(
    StremioLinkChoice choice, {
    required String addonName,
    required bool cached,
  }) {
    final stream = choice.stream;
    final description = stream.description?.trim() ?? '';
    final name = stream.name?.trim() ?? '';
    final filename = stream.fileName?.trim();
    final release = filename?.split(RegExp(r'[/\\]')).last;
    final stem = release?.replaceFirst(_videoExtension, '');
    final facts = [
      if (stem != null) stem,
      name,
      description,
    ].join('\n').replaceAll('_', ' ');
    final releaseTitle = stem
        ?.split(_titleEnd)
        .first
        .replaceAll(RegExp(r'[._]+'), ' ')
        .trim();
    final detectedSize = _size.firstMatch(facts);
    final amount = double.tryParse(
      detectedSize?[1]?.replaceAll(',', '.') ?? '',
    );
    final sizeInBytes = amount == null
        ? null
        : amount *
              switch (detectedSize?[2]?.toLowerCase()) {
                'tb' || 'tib' => 1099511627776,
                'gb' || 'gib' => 1073741824,
                'mb' || 'mib' => 1048576,
                _ => 1024,
              };
    final resolution = _lookup(facts, _resolutions);
    final quality = _lookup(facts, _qualities);
    final languages = <String>{
      ...?_languages.firstMatch(description)?[1]?.split(RegExp(r'\s*[,/|]\s*')),
      ..._tags(facts, _languageTags),
    }..removeWhere((language) => language.trim().isEmpty);
    return {
      'stream.title': releaseTitle?.isNotEmpty == true
          ? releaseTitle
          : (name.isNotEmpty ? name : choice.label),
      'stream.year': int.tryParse(_year.firstMatch(stem ?? facts)?[0] ?? ''),
      'stream.resolution': resolution,
      'stream.quality': quality,
      'stream.visualTags': _tags(facts, _visual),
      'stream.encode': _lookup(facts, _encodes),
      'stream.audioTags': _tags(facts, _audio),
      'stream.audioChannels': _tags(facts, _channels),
      'stream.languages': languages.toList(),
      'stream.size': (stream.videoSize ?? 0) > 0
          ? stream.videoSize
          : (sizeInBytes?.isFinite == true ? sizeInBytes?.round() : null),
      'stream.releaseGroup':
          _groupLabel.firstMatch(description)?[1]?.trim() ??
          _groupSuffix.firstMatch(stem ?? '')?[1],
      'stream.indexer': _indexer.firstMatch(description)?[1]?.trim(),
      'stream.filename': release,
      'stream.type': cached ? 'Debrid' : 'p2p',
      'service.cached': cached,
      'service.shortName': 'TB',
      'service.name': 'TorBox',
      'addon.name': addonName,
    };
  }

  static RegExp _pattern(String pattern) =>
      RegExp(pattern, caseSensitive: false);
  static final _videoExtension = _pattern(
    r'\.(mkv|mp4|m4v|webm|mov|avi|ts|m2ts)$',
  );
  static final _year = _pattern(r'\b(?:19|20)\d{2}\b');
  static final _titleEnd = _pattern(
    r'(?:[ ._-]+|\s*\()(?:19\d{2}|20\d{2}|[sS]\d{2}[eE]\d{2}|2160p|4k|1080p|720p)\b',
  );
  static final _size = _pattern(
    r'\b(\d+(?:[.,]\d+)?)\s*(tib|tb|gib|gb|mib|mb|kib|kb)\b',
  );
  static final _groupSuffix = _pattern(r'-([a-z0-9][a-z0-9._]*)$');
  static final _groupLabel = _pattern(
    r'(?:^|\n)\s*(?:release group|group)\s*:\s*([^\n]+)',
  );
  static final _indexer = _pattern(
    r'(?:^|\n)\s*(?:indexer|tracker)\s*:\s*([^\n]+)',
  );
  static final _languages = _pattern(
    r'(?:^|\n)\s*(?:audio languages?|languages?)\s*:\s*([^\n]+)',
  );

  static final _resolutions = {
    '2160p': _pattern(r'\b(?:2160p|4k)\b'),
    '1080p': _pattern(r'\b1080p\b'),
    '720p': _pattern(r'\b720p\b'),
  };
  static final _qualities = {
    'BluRay REMUX': _pattern(r'\bremux\b'),
    'WEB-DL': _pattern(r'\bweb[ .-]*dl\b'),
    'BluRay': _pattern(r'\b(?:blu[ .-]*ray|bdrip)\b'),
    'WEBRip': _pattern(r'\bweb[ .-]*rip\b'),
  };
  static final _visual = {
    'DV': _pattern(r'\b(?:dv|dovi|dolby[ .-]*vision)\b'),
    'HDR10+': _pattern(r'\bhdr10\+|\bhdr10[ .-]*plus\b'),
    'HDR': _pattern(r'\bhdr(?:10(?!\+|[ .-]*plus\b))?\b'),
    '10bit': _pattern(r'\b(?:10[ .-]*bit|hi10p)\b'),
  };
  static final _encodes = {
    'HEVC': _pattern(r'\b(?:hevc|[xh][ .-]?265)\b'),
    'AVC': _pattern(r'\b(?:avc|[xh][ .-]?264)\b'),
    'AV1': _pattern(r'\bav1\b'),
  };
  static final _audio = {
    'Atmos': _pattern(r'\batmos\b'),
    'TrueHD': _pattern(r'\btrue[ .-]*hd\b'),
    'DTS-HD MA': _pattern(r'\bdts[ .-]*hd[ .-]*ma\b'),
    'DDP': _pattern(r'\b(?:ddp|dd\+|e[ .-]*ac[ .-]*3)(?=\b|[^a-z0-9]|$)'),
    'AAC': _pattern(r'\baac(?:2(?=\.0))?\b'),
    'FLAC': _pattern(r'\bflac\b'),
  };
  static final _channels = {
    '7.1': _pattern(r'(?<!\d)7[ .]1(?!\d)'),
    '5.1': _pattern(r'(?<!\d)5[ .]1(?!\d)'),
    '2.0': _pattern(r'(?<!\d)2[ .]0(?!\d)'),
  };
  static final _languageTags = {
    for (final language in [
      'English',
      'Japanese',
      'Spanish',
      'French',
      'German',
      'Italian',
      'Portuguese',
      'Arabic',
      'Hindi',
      'Chinese',
      'Korean',
      'Turkish',
      'Indonesian',
      'Russian',
    ])
      language: _pattern('\\b$language\\b'),
  };

  static Iterable<String> _tags(String text, Map<String, RegExp> patterns) =>
      patterns.entries
          .where((entry) => entry.value.hasMatch(text))
          .map((entry) => entry.key);
  static String? _lookup(String text, Map<String, RegExp> patterns) =>
      _tags(text, patterns).firstOrNull;
}
