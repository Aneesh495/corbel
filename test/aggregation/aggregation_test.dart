import 'package:test/test.dart';

import 'package:corbel/src/aggregation/date_histogram.dart';
import 'package:corbel/src/aggregation/range_aggregation.dart';
import 'package:corbel/src/aggregation/stats_aggregation.dart';
import 'package:corbel/src/aggregation/t_digest.dart';
import 'package:corbel/src/aggregation/terms_aggregation.dart';
import 'package:corbel/src/core/document.dart';
import 'package:corbel/src/core/schema.dart';
import 'package:corbel/src/index/segment_reader.dart';
import 'package:corbel/src/index/segment_writer.dart';
import 'package:corbel/src/storage/directory.dart';

void main() {
  test('range bucket binary index preserves literal membership and probe bounds', () {
    final disjoint = List<RangeBucketSpec>.generate(1024,
      (i) => RangeBucketSpec(from: i * 3, to: i * 3 + 2)).reversed.toList();
    final indexed = RangeBucketMatcher(disjoint);
    expect(indexed.usesBinarySearch, isTrue);
    var work = 0;
    for (var value = -2; value <= 3074; value++) {
      final result = <int>[];
      final expected = [for (var i = 0; i < disjoint.length; i++)
        if (disjoint[i].contains(value)) i];
      final probes = indexed.visitMatches(value, result.add);
      expect(result, expected);
      expect(probes, lessThanOrEqualTo(12));
      work += probes;
    }
    expect(work, lessThan(3077 * 12));
    final bounded = RangeBucketMatcher(const [
      RangeBucketSpec(from: 10), RangeBucketSpec(to: 0),
      RangeBucketSpec(from: 0, to: 10),
    ]);
    expect(bounded.usesBinarySearch, isTrue);
    for (final v in [double.negativeInfinity, -1, 0, 9, 10, double.infinity, double.nan]) {
      final got = <int>[];
      bounded.visitMatches(v, got.add);
      expect(got, [for (var i=0; i<bounded.ranges.length; i++)
        if (bounded.ranges[i].contains(v)) i]);
    }
    final overlap = RangeBucketMatcher(const [
      RangeBucketSpec(from: 0, to: 4), RangeBucketSpec(from: 2, to: 6),
      RangeBucketSpec(from: 3, to: 3), RangeBucketSpec(from: double.nan),
    ]);
    expect(overlap.usesBinarySearch, isFalse);
    final hits=<int>[];
    expect(overlap.visitMatches(3, hits.add), 4);
    expect(hits, [0,1]);
    print('Native range bucket probes: literal ${3077*1024}, indexed $work');
  });

  test('frozen percentile projection preserves order and scalar snapshot evidence', () {
    TDigest source(double delta) {
      final d = TDigest(delta: delta);
      for (var i=0;i<137;i++) {
        d.add(((i*73)%97-48).toDouble(), (i%7+1).toDouble());
      }
      return d;
    }
    final qs=[0.75,0.0,0.25,0.5,1.0,0.25,-1.0,2.0, double.nan];
    for (final delta in [5.0,100.0,100000.0]) {
      final d=source(delta);
      final before=d.centroidCount;
      final expected=qs.map((q)=>source(delta).quantile(q)).toList();
      final actual=d.quantiles(qs);
      for (var i=0;i<qs.length;i++) {
        if (expected[i].isNaN) {
          expect(actual[i].isNaN,isTrue);
        } else {
          expect(actual[i],expected[i]);
        }
      }
      expect(d.centroidCount,before);
      final reversed=d.quantiles(qs.reversed.toList()).reversed.toList();
      for (var i=0;i<qs.length;i++) {
        if (actual[i].isNaN) {
          expect(reversed[i].isNaN,isTrue);
        } else {
          expect(reversed[i],actual[i]);
        }
      }
      final aggregate=PercentilesAggregationResult(name:'frozen',percents:[75,25,50],tDigest:d);
      expect(aggregate.toJson(),aggregate.toJson());
      expect(d.centroidCount,before);
    }
    expect(TDigest().quantiles([0,0.5,1]).every((v)=>v.isNaN),isTrue);
  });

  test('shared centroid sweep matches repeated scalar scan on fixed support', () {
    TDigest source(){
      final d=TDigest(delta:100000);
      for(var i=0;i<2048;i++) {
        d.add(((i*3571)%8191).toDouble());
      }
      return d;
    }
    final qs=List<double>.generate(257,(i)=>i/256);
    final old=<int>[], fresh=<int>[];
    for(var rep=0;rep<5;rep++){
      final a=source(), b=source();
      late List<double> left,right;
      void separate(){
        final clock=Stopwatch()..start();
        left=qs.map(a.quantile).toList();
        old.add(clock.elapsedMicroseconds);
      }
      void shared(){
        final clock=Stopwatch()..start();
        right=b.quantiles(qs);
        fresh.add(clock.elapsedMicroseconds);
      }
      if(rep.isEven){separate();shared();}else{shared();separate();}
      expect(left,right);
      expect(b.centroidCount,2048);
    }
    old.sort();fresh.sort();
    print('Dart 2048 fixed centroids /257 queries: repeated ${old[2]}us shared ${fresh[2]}us; exact equality');
  });

  test('segment statistic reductions reject incompatible named definitions', () {
    const left=StatsAggregationResult(name: 'price', count: 1, min: 1, max: 1, sum: 1, m2: 0);
    const right=StatsAggregationResult(name: 'quantity', count: 1, min: 2, max: 2, sum: 2, m2: 0);
    const empty=StatsAggregationResult(name: 'quantity', count: 0, min: 0, max: 0, sum: 0, m2: 0);
    expect(() => left.mergeWith(right), throwsArgumentError);
    expect(() => left.mergeWith(empty), throwsArgumentError);
    final digest=TDigest()..add(1);
    final otherDigest=TDigest()..add(2);
    final a=PercentilesAggregationResult(name: 'price', percents: [50, 95], tDigest: digest);
    final b=PercentilesAggregationResult(name: 'price', percents: [50, 99], tDigest: otherDigest);
    final c=PercentilesAggregationResult(name: 'quantity', percents: [50, 95], tDigest: otherDigest);
    expect(() => a.mergeWith(b), throwsArgumentError);
    expect(() => a.mergeWith(c), throwsArgumentError);
    final same=PercentilesAggregationResult(name: 'price', percents: [50, 95], tDigest: otherDigest);
    final merged=a.mergeWith(same) as PercentilesAggregationResult;
    expect(merged.tDigest.totalWeight, 2);
    expect(merged.tDigest.quantile(0.5), 1.5);
    expect(digest.totalWeight, 1);
  });

  group('Live Segment Columnar Aggregations', () {
    late RAMDirectory dir;
    late Schema schema;
    late SegmentReader reader;

    setUp(() {
      dir = RAMDirectory();
      schema = Schema(
        fields: {
          'category': FieldDefinition.string('category', docValues: true),
          'price': FieldDefinition.int64('price', docValues: true),
          'created_at': FieldDefinition.int64('created_at', docValues: true),
        },
      );

      final writer = SegmentWriter(
        segmentName: '_agg_seg_0',
        schema: schema,
        directory: dir,
      );

      // Doc 0
      writer.addDocument(Document.fromMap('d0', {
        'category': 'electronics',
        'price': 100,
        'created_at': 1609459200000, // 2021-01-01T00:00:00Z
      }));

      // Doc 1
      writer.addDocument(Document.fromMap('d1', {
        'category': 'electronics',
        'price': 200,
        'created_at': 1609545600000, // 2021-01-02T00:00:00Z
      }));

      // Doc 2
      writer.addDocument(Document.fromMap('d2', {
        'category': 'books',
        'price': 50,
        'created_at': 1609632000000, // 2021-01-03T00:00:00Z
      }));

      // Doc 3
      writer.addDocument(Document.fromMap('d3', {
        'category': 'clothing',
        'price': 150,
        'created_at': 1609718400000, // 2021-01-04T00:00:00Z
      }));

      // Doc 4
      writer.addDocument(Document.fromMap('d4', {
        'category': 'electronics',
        'price': 300,
        'created_at': 1609804800000, // 2021-01-05T00:00:00Z
      }));

      final info = writer.flush();
      reader = SegmentReader.open(info: info, directory: dir);
    });

    tearDown(() {
      reader.close();
    });

    test('TermsAggregation groups by categories and returns top-k buckets', () {
      final termsAgg = const TermsAggregation(
        name: 'top_categories',
        field: 'category',
        size: 2,
      );

      final collector = termsAgg.newCollector(reader);
      for (var docId = 0; docId < reader.maxDoc; docId++) {
        collector.collect(docId);
      }

      final result = collector.buildResult() as TermsAggregationResult;
      final buckets = result.buckets;

      // electronics: 3, books: 1, clothing: 1. With size 2, electronics must be first.
      expect(buckets.length, equals(2));
      expect(buckets[0].key, equals('electronics'));
      expect(buckets[0].count, equals(3));

      final json = result.toJson();
      expect(json['buckets'], hasLength(2));
      expect(json['sum_other_doc_count'], equals(1));
    });


    test('numeric bucket reduction rejects incompatible schemas and unordered values', () {
      const first = RangeAggregationResult(name: 'price', ranges: [
        RangeBucketSpec(key: 'low', to: 100),
        RangeBucketSpec(key: 'high', from: 100),
      ], counts: [3, 4]);
      const compatible = RangeAggregationResult(name: 'price', ranges: [
        RangeBucketSpec(key: 'low', to: 100),
        RangeBucketSpec(key: 'high', from: 100),
      ], counts: [2, 1]);
      expect((first.mergeWith(compatible) as RangeAggregationResult).counts, [5, 5]);
      for (final other in [
        const RangeAggregationResult(name: 'price', ranges: [
          RangeBucketSpec(key: 'low', to: 90),
          RangeBucketSpec(key: 'high', from: 90),
        ], counts: [2, 1]),
        const RangeAggregationResult(name: 'price', ranges: [
          RangeBucketSpec(key: 'high', from: 100),
          RangeBucketSpec(key: 'low', to: 100),
        ], counts: [2, 1]),
        const RangeAggregationResult(name: 'price', ranges: [
          RangeBucketSpec(key: 'low', to: 100),
        ], counts: [2]),
        const RangeAggregationResult(name: 'different', ranges: [
          RangeBucketSpec(key: 'low', to: 100),
          RangeBucketSpec(key: 'high', from: 100),
        ], counts: [2, 1]),
      ]) {
        expect(() => first.mergeWith(other), throwsArgumentError);
      }
      expect(const RangeBucketSpec(from: 1, to: 10).contains(double.nan), isFalse);
      expect(const RangeBucketSpec().contains(double.nan), isFalse);
      expect(const RangeBucketSpec(from: 1, to: 10).contains(1), isTrue);
      expect(const RangeBucketSpec(from: 1, to: 10).contains(10), isFalse);
    });

    test('date buckets cannot merge differently configured intervals or floors', () {
      const first = DateHistogramResult(
        name: 'date', intervalMs: 1000, minDocCount: 0, buckets: {0: 2},
      );
      const compatible = DateHistogramResult(
        name: 'date', intervalMs: 1000, minDocCount: 0, buckets: {0: 3, 1000: 1},
      );
      expect((first.mergeWith(compatible) as DateHistogramResult).buckets, {0: 5, 1000: 1});
      for (final other in [
        const DateHistogramResult(name: 'date', intervalMs: 2000, minDocCount: 0, buckets: {0: 3}),
        const DateHistogramResult(name: 'date', intervalMs: 1000, minDocCount: 1, buckets: {0: 3}),
        const DateHistogramResult(name: 'other', intervalMs: 1000, minDocCount: 0, buckets: {0: 3}),
      ]) {
        expect(() => first.mergeWith(other), throwsArgumentError);
      }
    });

    test('RangeAggregation buckets prices into numeric intervals', () {
      final rangeAgg = const RangeAggregation(
        name: 'price_ranges',
        field: 'price',
        ranges: [
          RangeBucketSpec(key: 'cheap', to: 100),
          RangeBucketSpec(key: 'medium', from: 100, to: 250),
          RangeBucketSpec(key: 'expensive', from: 250),
        ],
      );

      final collector = rangeAgg.newCollector(reader);
      for (var docId = 0; docId < reader.maxDoc; docId++) {
        collector.collect(docId);
      }

      final result = collector.buildResult() as RangeAggregationResult;
      final json = result.toJson();
      final buckets = json['buckets'] as List;

      // cheap (< 100): doc 2 (50) -> 1
      // medium [100, 250): doc 0 (100), doc 1 (200), doc 3 (150) -> 3
      // expensive (>= 250): doc 4 (300) -> 1
      expect(buckets[0]['doc_count'], equals(1));
      expect(buckets[1]['doc_count'], equals(3));
      expect(buckets[2]['doc_count'], equals(1));
    });

    test('DateHistogramAggregation buckets timestamps by day intervals', () {
      final dateAgg = const DateHistogramAggregation(
        name: 'daily_orders',
        field: 'created_at',
        interval: Duration(days: 1),
      );

      final collector = dateAgg.newCollector(reader);
      for (var docId = 0; docId < reader.maxDoc; docId++) {
        collector.collect(docId);
      }

      final result = collector.buildResult() as DateHistogramResult;
      final json = result.toJson();
      final buckets = json['buckets'] as List;

      // 5 distinct days
      expect(buckets.length, equals(5));
      for (final b in buckets) {
        expect(b['doc_count'], equals(1));
      }
    });


    test('Date histogram uses floor buckets on both sides of the epoch', () {
      final local = RAMDirectory();
      final writer = SegmentWriter(
        segmentName: '_epoch_boundaries',
        schema: schema,
        directory: local,
      );
      const values = [-2001, -2000, -1001, -1000, -999, -1, 0, 1, 999, 1000];
      for (var i = 0; i < values.length; i++) {
        writer.addDocument(Document.fromMap('d$i', {'created_at': values[i]}));
      }
      final segment = SegmentReader.open(info: writer.flush(), directory: local);
      try {
        final agg = const DateHistogramAggregation(
          name: 'seconds', field: 'created_at', interval: Duration(seconds: 1),
        );
        final collector = agg.newCollector(segment);
        for (var i = 0; i < segment.maxDoc; i++) {
          collector.collect(i);
        }
        final result = collector.buildResult() as DateHistogramResult;
        expect(result.buckets, {-3000: 1, -2000: 2, -1000: 3, 0: 3, 1000: 1});
        final rows = result.toJson()['buckets'] as List;
        expect(rows.first['key_as_string'], '1969-12-31T23:59:57.000Z');
        expect(rows.last['key_as_string'], '1970-01-01T00:00:01.000Z');
        for (final bad in [Duration.zero, const Duration(microseconds: 999),
                          const Duration(seconds: -1)]) {
          expect(() => DateHistogramAggregation(
            name: 'invalid', field: 'created_at', interval: bad,
          ).newCollector(segment), throwsArgumentError);
        }
      } finally {
        segment.close();
      }
    });

    test('StatsAggregation calculates count, min, max, avg, and variance', () {
      final statsAgg = const StatsAggregation(
        name: 'price_stats',
        field: 'price',
      );

      final collector = statsAgg.newCollector(reader);
      for (var docId = 0; docId < reader.maxDoc; docId++) {
        collector.collect(docId);
      }

      final result = collector.buildResult() as StatsAggregationResult;

      // Prices: 100, 200, 50, 150, 300
      // Sum = 800, Count = 5, Avg = 160, Min = 50, Max = 300
      expect(result.count, equals(5));
      expect(result.min, equals(50.0));
      expect(result.max, equals(300.0));
      expect(result.sum, equals(800.0));
      expect(result.avg, equals(160.0));
      expect(result.variance, greaterThan(0.0));
    });
    test('Stats variance is invariant to a large exactly represented offset and segment splits', () {
      const origin = 4503599627370496;
      final agg = const StatsAggregation(name: 'offset_stats', field: 'price');
      StatsAggregationResult collect(String name, List<int> values) {
        final local = RAMDirectory();
        final writer = SegmentWriter(segmentName: name, schema: schema, directory: local);
        for (var i = 0; i < values.length; i++) {
          writer.addDocument(Document.fromMap('d$i', {'price': values[i]}));
        }
        final info = writer.flush();
        final segment = SegmentReader.open(info: info, directory: local);
        try {
          final collector = agg.newCollector(segment);
          for (var i = 0; i < segment.maxDoc; i++) {
            collector.collect(i);
          }
          return collector.buildResult() as StatsAggregationResult;
        } finally {
          segment.close();
        }
      }

      final whole = collect('_whole', [origin, origin + 1, origin + 2]);
      final half = collect('_first', [origin, origin + 1]);
      final single = collect('_second', [origin + 2]);
      final merged = half.mergeWith(single) as StatsAggregationResult;
      final reversed = single.mergeWith(half) as StatsAggregationResult;
      for (final result in [whole, merged, reversed]) {
        expect(result.count, 3);
        expect(result.avg, (origin + 1).toDouble());
        expect(result.variance, closeTo(1.0, 1e-12));
        expect(result.stdDeviation, closeTo(1.0, 1e-12));
      }
    });

    test('float64 aggregation decodes stored fractional and integer input values', () {
      final floatSchema = Schema(fields: {
        'price': FieldDefinition.float64('price', docValues: true),
      });
      final local = RAMDirectory();
      final writer = SegmentWriter(
        segmentName: '_float_decode', schema: floatSchema, directory: local,
      );
      final values = <num>[0.25, 0.5, 0];
      for (var i = 0; i < values.length; i++) {
        writer.addDocument(Document.fromMap('d$i', {'price': values[i]}));
      }
      final segment = SegmentReader.open(info: writer.flush(), directory: local);
      try {
        final stats = const StatsAggregation(name: 'float_stats', field: 'price')
            .newCollector(segment);
        final percentiles = const PercentilesAggregation(name: 'float_percentiles', field: 'price')
            .newCollector(segment);
        for (var i = 0; i < values.length; i++) {
          stats.collect(i);
          percentiles.collect(i);
        }
        final result = stats.buildResult() as StatsAggregationResult;
        final digest = (percentiles.buildResult() as PercentilesAggregationResult).tDigest;
        expect(result.min, 0.0);
        expect(result.max, 0.5);
        expect(result.avg, closeTo(0.25, 1e-15));
        expect(digest.quantile(0), 0.0);
        expect(digest.quantile(1), 0.5);
      } finally {
        segment.close();
      }
    });

    test('Stats merged finite mean survives an overflowing displacement', () {
      const positive = StatsAggregationResult(
        name: 'extreme_merge', count: 1, min: 1e308, max: 1e308,
        sum: 1e308, m2: 0.0, meanOrigin: 1e308, meanOffset: 0.0,
      );
      const negative = StatsAggregationResult(
        name: 'extreme_merge', count: 1, min: -1e308, max: -1e308,
        sum: -1e308, m2: 0.0, meanOrigin: -1e308, meanOffset: 0.0,
      );
      final merged = positive.mergeWith(negative) as StatsAggregationResult;
      expect(merged.avg, 0.0);
      expect(merged.variance, double.infinity);
      final reversed = negative.mergeWith(positive) as StatsAggregationResult;
      expect(reversed.avg, 0.0);
      expect(reversed.variance, double.infinity);
    });

    test('Numeric DocValues preserve the entire signed 64-bit span', () {
      final integerSchema = Schema(fields: {
        'price': FieldDefinition.int64('price', docValues: true),
      });
      final local = RAMDirectory();
      final writer = SegmentWriter(
        segmentName: '_signed_span', schema: integerSchema, directory: local,
      );
      const values = [
        -0x7fffffffffffffff - 1, -1, 0, 1, 0x7fffffffffffffff,
      ];
      for (var i = 0; i < values.length; i++) {
        writer.addDocument(Document.fromMap('d$i', {'price': values[i]}));
      }
      final segment = SegmentReader.open(info: writer.flush(), directory: local);
      try {
        final numeric = segment.getNumericDocValues('price')!;
        for (var i = 0; i < values.length; i++) {
          expect(numeric.get(i), values[i]);
        }
      } finally {
        segment.close();
      }
    });

    test('Stats finite streamed mean survives an overflowing displacement', () {
      final floatSchema = Schema(fields: {
        'price': FieldDefinition.float64('price', docValues: true),
      });
      final agg = const StatsAggregation(name: 'extreme_stream', field: 'price');
      StatsAggregationResult collect(String name, List<double> values) {
        final local = RAMDirectory();
        final writer = SegmentWriter(
          segmentName: name, schema: floatSchema, directory: local,
        );
        for (var i = 0; i < values.length; i++) {
          writer.addDocument(Document.fromMap('d$i', {'price': values[i]}));
        }
        final segment = SegmentReader.open(info: writer.flush(), directory: local);
        try {
          final collector = agg.newCollector(segment);
          for (var i = 0; i < values.length; i++) {
            collector.collect(i);
          }
          return collector.buildResult() as StatsAggregationResult;
        } finally {
          segment.close();
        }
      }
      for (final values in [
        [1e308, -1e308, 1e308, -1e308],
        [-1e308, 1e308, -1e308, 1e308],
        [1e308, 1e308, -1e308, -1e308],
      ]) {
        final result = collect('_extremes', values);
        expect(result.avg, closeTo(0.0, 1e294));
        expect(result.variance, double.infinity);
        final first = collect('_first_extremes', values.sublist(0, 2));
        final second = collect('_second_extremes', values.sublist(2));
        final merged = first.mergeWith(second) as StatsAggregationResult;
        expect(merged.avg, closeTo(0.0, 1e294));
        expect(merged.variance, double.infinity);
      }
      final same = collect('_equal_extremes', [1e308, 1e308, 1e308]);
      expect(same.avg, 1e308);
      expect(same.variance, 0.0);
    });

    test('Stats merged means remain finite when weighted displacement overflows', () {
      StatsAggregationResult segment(double value, int count) =>
          StatsAggregationResult(name: 'mean', count: count, min: value,
              max: value, sum: value * count, m2: 0.0,
              meanOrigin: value, meanOffset: 0.0);
      for (final pair in [
        (segment(0.0, 2), segment(1e308, 2), 5e307),
        (segment(-1e308, 1), segment(1e308, 1), 0.0),
        (segment(-1e308, 1), segment(1e308, 3), 5e307),
      ]) {
        final forward = pair.$1.mergeWith(pair.$2) as StatsAggregationResult;
        final reverse = pair.$2.mergeWith(pair.$1) as StatsAggregationResult;
        for (final result in [forward, reverse]) {
          expect(result.avg.isFinite, isTrue);
          expect(result.avg / 1e308, closeTo(pair.$3 / 1e308, 1e-14));
          expect(result.variance, double.infinity);
        }
      }
    });

    test('Stats finite merged second moments avoid intermediate count overflow', () {
      StatsAggregationResult segment(double value, int count) =>
          StatsAggregationResult(name: 'moment', count: count, min: value,
              max: value, sum: value * count, m2: 0.0,
              meanOrigin: value, meanOffset: 0.0);
      for (final item in [(1e154, 2, 2, 1.0), (1.4e154, 1, 1, 0.98),
                          (1e154, 1, 3, 0.75), (2.0, 3, 3, 0.0)]) {
        final left = segment(0.0, item.$2);
        final right = segment(item.$1, item.$3);
        for (final result in [left.mergeWith(right), right.mergeWith(left)]) {
          final merged = result as StatsAggregationResult;
          if (item.$1 == 2.0) {
            expect(merged.m2, 6.0);
          } else {
            expect(merged.m2.isFinite, isTrue);
            expect(merged.m2 / 1e308, closeTo(item.$4, 1e-14));
            expect(merged.variance.isFinite, isTrue);
          }
        }
      }
    });

    test('Stats summation preserves small signed residual across segment merges', () {
      const high = 9007199254740992;
      final agg = const StatsAggregation(name: 'signed_sum', field: 'price');
      StatsAggregationResult collect(String name, List<int> values) {
        final local = RAMDirectory();
        final writer = SegmentWriter(segmentName: name, schema: schema, directory: local);
        for (var i = 0; i < values.length; i++) {
          writer.addDocument(Document.fromMap('d$i', {'price': values[i]}));
        }
        final segment = SegmentReader.open(info: writer.flush(), directory: local);
        try {
          final collector = agg.newCollector(segment);
          for (var i = 0; i < segment.maxDoc; i++) {
            collector.collect(i);
          }
          return collector.buildResult() as StatsAggregationResult;
        } finally {
          segment.close();
        }
      }
      for (final values in [
        [high, 1, -high], [-high, 1, high],
        [high, -high, 1], [1, high, -high],
      ]) {
        final whole = collect('_sum_whole', values);
        final first = collect('_sum_first', values.sublist(0, 2));
        final last = collect('_sum_last', values.sublist(2));
        for (final result in [
          whole, first.mergeWith(last) as StatsAggregationResult,
          last.mergeWith(first) as StatsAggregationResult,
        ]) {
          expect(result.count, 3);
          expect(result.sum, 1.0);
          expect(result.toJson()['sum'], 1.0);
        }
      }
    });

  });

  group('TDigest Streaming Percentiles Sketch Tests', () {
    test('invalid mass and overflowing merges leave the digest unchanged', () {
      for (final delta in [0.0, -1.0, double.nan, double.infinity]) {
        expect(() => TDigest(delta: delta), throwsArgumentError);
      }
      final digest = TDigest();
      digest.add(10, 1);
      for (final weight in [-1.0, double.nan, double.infinity]) {
        expect(() => digest.add(-100, weight), throwsArgumentError);
        expect(digest.totalWeight, 1.0);
        expect(digest.centroidCount, 1);
        expect(digest.min, 10.0);
      }
      final huge = TDigest();
      huge.add(1, double.maxFinite);
      expect(() => huge.add(2, double.maxFinite), throwsArgumentError);
      final other = TDigest();
      other.add(3, double.maxFinite);
      expect(() => huge.merge(other), throwsArgumentError);
      expect(huge.totalWeight, double.maxFinite);
      expect(huge.centroidCount, 1);
      expect(huge.max, 1.0);
      expect(huge.quantile(0.5), 1.0);
    });

    test('large finite weights do not overflow the compression threshold', () {
      final digest = TDigest(delta: 100);
      for (final value in [1.0, 2.0, 3.0]) {
        digest.add(value, 4e307);
      }
      digest.compress();
      expect(digest.totalWeight.isFinite, isTrue);
      expect(digest.centroidCount, 3);
      expect(digest.quantile(0.5), closeTo(2.0, 1e-12));
    });

    test('zero-weight observations do not change the digest support or mass', () {
      final empty = TDigest();
      empty.add(-100, 0);
      expect(empty.totalWeight, 0.0);
      expect(empty.centroidCount, 0);
      expect(empty.quantile(0.5).isNaN, isTrue);
      final digest = TDigest();
      digest.add(10, 1);
      digest.add(20, 1);
      digest.add(-100, 0);
      digest.add(100, -0.0);
      expect(digest.totalWeight, 2.0);
      expect(digest.min, 10.0);
      expect(digest.max, 20.0);
      expect(digest.quantile(0), 10.0);
      expect(digest.quantile(1), 20.0);
      expect(digest.quantile(0.5), 15.0);
      digest.merge(empty);
      expect(digest.totalWeight, 2.0);
      expect(digest.quantile(0), 10.0);
    });

    test('opposite extreme finite centroids retain exact bounded interpolation', () {
      final digest = TDigest();
      digest.add(-1e308);
      digest.add(1e308);
      expect(digest.quantile(0), -1e308);
      expect(digest.quantile(0.25), -1e308);
      expect(digest.quantile(0.5), 0.0);
      expect(digest.quantile(0.75), 1e308);
      expect(digest.quantile(1), 1e308);
      final centroid = Centroid(1e308, 1);
      centroid.add(-1e308, 1);
      expect(centroid.mean, 0.0);
      expect(centroid.weight, 2.0);
      final weighted = Centroid(-1e308, 1);
      weighted.add(1e308, 3);
      expect(weighted.mean, 5e307);
      expect(weighted.weight, 4.0);
    });

    test('unmerged centroids interpolate continuously between weighted centers', () {
      final digest = TDigest();
      digest.add(0);
      digest.add(10);
      digest.add(20);
      expect(digest.quantile(0), 0);
      expect(digest.quantile(1 / 3), closeTo(5, 1e-12));
      expect(digest.quantile(0.5), closeTo(10, 1e-12));
      expect(digest.quantile(2 / 3), closeTo(15, 1e-12));
      expect(digest.quantile(1), 20);
      var prior = -1.0;
      for (var i = 0; i <= 300; i++) {
        final value = digest.quantile(i / 300);
        expect(value, greaterThanOrEqualTo(prior));
        expect(value, inInclusiveRange(0.0, 20.0));
        if (i > 0) expect(value - prior, lessThanOrEqualTo(0.11));
        prior = value;
      }
      expect(digest.quantile(double.nan).isNaN, isTrue);
    });

    test('accurately estimates percentiles across uniform distribution', () {
      final td = TDigest(delta: 100.0);
      for (var i = 1; i <= 1000; i++) {
        td.add(i.toDouble());
      }

      expect(td.min, equals(1.0));
      expect(td.max, equals(1000.0));

      final p50 = td.quantile(0.5);
      final p90 = td.quantile(0.9);
      final p99 = td.quantile(0.99);

      // In [1..1000], median is ~500, p90 is ~900, p99 is ~990
      expect(p50, closeTo(500.0, 20.0));
      expect(p90, closeTo(900.0, 20.0));
      expect(p99, closeTo(990.0, 15.0));
    });

    test('merging a sketch preserves the source centroid values and weights', () {
      final source = TDigest(delta: 100.0);
      for (final value in [10.0, 20.0, 30.0]) {
        source.add(value);
      }
      final before = source.quantile(0.5);
      final a = TDigest(delta: 1.0);
      final b = TDigest(delta: 1.0);
      a.merge(source);
      expect(source.totalWeight, 3.0);
      expect(source.quantile(0.5), before);
      b.merge(source);
      expect(a.totalWeight, 3.0);
      expect(b.totalWeight, 3.0);
      expect(a.quantile(0.5), b.quantile(0.5));
      expect(source.quantile(0.5), before);
      source.merge(source);
      expect(source.totalWeight, 6.0);
      expect(source.min, 10.0);
      expect(source.max, 30.0);
    });

    test('centroid and percentile midpoint round complete subnormal value', () {
      final u = double.minPositive;
      for (final a in [-8, -7, -3, 1, 2, 7]) {
        final b = a + 1;
        final expected = (a.isEven ? a : b) * u;
        final centroid = Centroid(a * u, 1.0);
        centroid.add(b * u, 1.0);
        expect(centroid.mean, expected);
        final digest = TDigest();
        digest.add(a * u);
        digest.add(b * u);
        expect(digest.quantile(0.5), expected);
      }
      final huge = Centroid(double.maxFinite, 1.0);
      huge.add(double.maxFinite, 1.0);
      expect(huge.mean, double.maxFinite);
    });

    test('non-midpoint subnormal centroid interpolation rounds the full value', () {
      const u = double.minPositive;
      for (var a = -8; a <= 8; a++) {
        for (var b = -8; b <= 8; b++) {
          for (final k in [1, 3]) {
            // Independent integer quarter-unit oracle, round ties to even.
            final numerator = (4 - k) * a + k * b;
            final magnitude = numerator.abs();
            var rounded = magnitude ~/ 4;
            final remainder = magnitude % 4;
            if (remainder > 2 || (remainder == 2 && rounded.isOdd)) rounded++;
            final expected = (numerator < 0 ? -rounded : rounded) * u;
            final centroid = Centroid(a * u, (4 - k).toDouble());
            centroid.add(b * u, k.toDouble());
            expect(centroid.mean, expected, reason: '$a $b $k');
          }
        }
      }
      final digest = TDigest();
      digest.add(u);
      digest.add(3 * u);
      expect(digest.quantile(0.375), 2 * u);
      expect(digest.quantile(0.625), 2 * u);
    });


    test('centroid retains representable mass when the weight ratio underflows', () {
      // Independent powers of two: 2^k * 2^-k / 2^k == 2^-k.
      // The ratio alone is 2^-2k, below binary64's minimum.
      for (final k in [540, 600, 800, 900, 1000]) {
        var large = 1.0;
        var tiny = 1.0;
        for (var i = 0; i < k; i++) {
          large *= 2.0;
          tiny *= 0.5;
        }
        expect(tiny / large, 0.0);
        for (final sign in [-1.0, 1.0]) {
          final forward = Centroid(0.0, large);
          forward.add(sign * large, tiny);
          expect(forward.mean, sign * tiny, reason: 'forward k=$k sign=$sign');
          final reverse = Centroid(sign * large, tiny);
          reverse.add(0.0, large);
          expect(reverse.mean, sign * tiny, reason: 'reverse k=$k sign=$sign');
          expect(forward.weight, reverse.weight);
        }
      }
    });

    test('merging two independent TDigests maintains quantile accuracy', () {
      final td1 = TDigest(delta: 100.0);
      final td2 = TDigest(delta: 100.0);

      for (var i = 1; i <= 500; i++) {
        td1.add(i.toDouble());
      }
      for (var i = 501; i <= 1000; i++) {
        td2.add(i.toDouble());
      }

      td1.merge(td2);
      expect(td1.totalWeight, equals(1000.0));
      expect(td1.quantile(0.5), closeTo(500.0, 25.0));
    });
  });
}
