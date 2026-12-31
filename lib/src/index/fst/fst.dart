import 'dart:convert';
import '../../storage/index_input.dart';
import '../../storage/index_output.dart';
import '../../utils/bytes_ref.dart';
import 'fst_builder.dart';
import 'fst_node.dart';

class _TermFrame {
  final FstState state;
  final int output;
  int nextArc = 0;
  bool entered = false;

  _TermFrame(this.state, this.output);
}

class _FuzzyFrame {
  final FstState state;
  final int output;
  final int depth;
  final int start;
  final List<int> row;
  final int remaining;
  final int scalarStart;
  int nextArc = 0;
  bool entered = false;

  _FuzzyFrame(this.state, this.output, this.depth, this.start, this.row,
      this.remaining, this.scalarStart);
}

/// Minimal Deterministic Acyclic Finite State Transducer (FST) term dictionary.
/// Maps byte sequences (terms) to integer outputs (postings file offsets) with prefix and suffix sharing.
class Fst {
  final FstState root;

  Fst(this.root);

  /// Builds a minimal FST from a sequence of (BytesRef, int output) entries, sorting them lexicographically.
  factory Fst.fromSortedEntries(List<MapEntry<BytesRef, int>> entries) {
    final sorted = List<MapEntry<BytesRef, int>>.from(entries)
      ..sort((a, b) => a.key.compareTo(b.key));
    final builder = FstBuilder();
    for (final entry in sorted) {
      builder.add(entry.key, entry.value);
    }
    return Fst(builder.finish());
  }

  /// Factory helper from sorted string terms.
  factory Fst.fromSortedTerms(List<MapEntry<String, int>> terms) {
    final entries = terms
        .map((e) => MapEntry(BytesRef.fromString(e.key), e.value))
        .toList();
    return Fst.fromSortedEntries(entries);
  }

  /// Exact term lookup: returns output if term exists, null otherwise.
  int? get(BytesRef term) {
    var state = root;
    var accumulatedOutput = 0;

    for (var i = 0; i < term.length; i++) {
      final label = term[i];
      final arc = state.findArc(label);
      if (arc == null) return null;

      accumulatedOutput += arc.output;
      state = arc.target;
    }

    if (!state.isFinal) return null;
    return accumulatedOutput + state.finalOutput;
  }

  /// Exact string term lookup.
  int? getString(String term) => get(BytesRef.fromString(term));

  /// Finds all terms sharing the given prefix, returning matching terms and accumulated outputs.
  List<MapEntry<String, int>> prefixSearch(String prefix) {
    final prefixBytes = BytesRef.fromString(prefix);
    var state = root;
    var acc = 0;

    for (var i = 0; i < prefixBytes.length; i++) {
      final label = prefixBytes[i];
      final arc = state.findArc(label);
      if (arc == null) return [];
      acc += arc.output;
      state = arc.target;
    }

    final currentBytes = <int>[...prefixBytes.bytes.sublist(0, prefixBytes.length)];
    return _enumerate(state, acc, currentBytes, (_) => true);
  }

  /// Fuzzy search using Unicode scalar Levenshtein distance. The byte FST
  /// representation is unchanged; no edit operation is charged for a
  /// UTF-8 continuation byte.
  List<MapEntry<String, int>> fuzzySearch(String target, int maxEdits) =>
      fuzzySearchWithDistances(target, maxEdits)
          .map((match) => MapEntry(match.term, match.output)).toList();

  /// Carries the exact accepted distance to the query scorer. Only the
  /// diagonal band |prefix scalar count - target prefix count| <= maxEdits
  /// can contain a path with cost at most maxEdits.
  List<({String term, int output, int distance, int scalarLength})>
      fuzzySearchWithDistances(String target, int maxEdits) {
    if (maxEdits < 0) return [];
    final results = <({String term, int output, int distance, int scalarLength})>[];
    final targetScalars = target.runes.toList();
    final currentBytes = <int>[];
    final outside = maxEdits + 1;

    int at(List<int> row, int start, int col) {
      final offset = col - start;
      return offset >= 0 && offset < row.length ? row[offset] : outside;
    }

    final initialLength = targetScalars.length < maxEdits
        ? targetScalars.length : maxEdits;
    final stack = <_FuzzyFrame>[
      _FuzzyFrame(root, 0, 0, 0,
          List<int>.generate(initialLength + 1, (i) => i), 0, 0)
    ];
    while (stack.isNotEmpty) {
      final frame = stack.last;
      if (!frame.entered) {
        frame.entered = true;
        if (frame.state.isFinal) {
          if (frame.remaining != 0) {
            throw const FormatException('Incomplete UTF-8 FST term');
          }
          final distance = at(frame.row, frame.start, targetScalars.length);
          if (distance <= maxEdits) {
            results.add((term: utf8.decode(currentBytes),
                output: frame.output + frame.state.finalOutput,
                distance: distance, scalarLength: frame.depth));
          }
        }
      }
      if (frame.nextArc == frame.state.arcs.length) {
        stack.removeLast();
        if (stack.isNotEmpty) currentBytes.removeLast();
        continue;
      }

      final arc = frame.state.arcs[frame.nextArc++];
      final byte = arc.label;
      currentBytes.add(byte);
      var pending = frame.remaining;
      var from = frame.scalarStart;
      if (frame.remaining == 0) {
        from = currentBytes.length - 1;
        if (byte < 0x80) {
          pending = 0;
        } else if (byte >= 0xc2 && byte <= 0xdf) {
          pending = 1;
        } else if (byte >= 0xe0 && byte <= 0xef) {
          pending = 2;
        } else if (byte >= 0xf0 && byte <= 0xf4) {
          pending = 3;
        } else {
          throw const FormatException('Invalid UTF-8 leading byte in FST');
        }
      } else {
        if ((byte & 0xc0) != 0x80) {
          throw const FormatException('Invalid UTF-8 continuation in FST');
        }
        pending--;
      }
      if (pending != 0) {
        // Continuation bytes share the immutable row. The scalar count
        // advances only after the complete UTF-8 scalar is decoded.
        stack.add(_FuzzyFrame(arc.target, frame.output + arc.output,
            frame.depth, frame.start, frame.row, pending, from));
        continue;
      }

      final scalar = byte < 0x80 && frame.remaining == 0 ? byte
          : utf8.decode(currentBytes.sublist(from)).runes.single;
      final nextDepth = frame.depth + 1;
      final lo = nextDepth > maxEdits ? nextDepth - maxEdits : 0;
      final hi = nextDepth + maxEdits < targetScalars.length
          ? nextDepth + maxEdits : targetScalars.length;
      final next = <int>[];
      var minCost = outside;
      for (var col = lo; col <= hi; col++) {
        var cost = outside;
        if (col == 0) {
          cost = nextDepth;
        } else {
          final deletion = at(frame.row, frame.start, col) + 1;
          final insertion = at(next, lo, col - 1) + 1;
          final substitution = at(frame.row, frame.start, col - 1) +
              (targetScalars[col - 1] == scalar ? 0 : 1);
          if (deletion < cost) cost = deletion;
          if (insertion < cost) cost = insertion;
          if (substitution < cost) cost = substitution;
        }
        next.add(cost);
        if (cost < minCost) minCost = cost;
      }
      if (minCost <= maxEdits) {
        stack.add(_FuzzyFrame(arc.target, frame.output + arc.output,
            nextDepth, lo, next, 0, 0));
      } else {
        currentBytes.removeLast();
      }
    }

    return results;
  }

  /// Traverses all terms in the FST matching [predicate].
  List<MapEntry<String, int>> searchMatching(bool Function(String term) predicate) {
    return _enumerate(root, 0, <int>[], predicate);
  }

  // Retain the term path, not a visited-state set: a shared suffix can
  // describe many distinct terms, with a different accumulated output.
  List<MapEntry<String, int>> _enumerate(
      FstState start, int output, List<int> path,
      bool Function(String) predicate) {
    final results = <MapEntry<String, int>>[];
    final stack = <_TermFrame>[_TermFrame(start, output)];
    while (stack.isNotEmpty) {
      final frame = stack.last;
      if (!frame.entered) {
        frame.entered = true;
        if (frame.state.isFinal) {
          final term = utf8.decode(path);
          if (predicate(term)) {
            results.add(MapEntry(term, frame.output + frame.state.finalOutput));
          }
        }
      }
      if (frame.nextArc == frame.state.arcs.length) {
        stack.removeLast();
        if (stack.isNotEmpty) path.removeLast();
      } else {
        final arc = frame.state.arcs[frame.nextArc++];
        path.add(arc.label);
        stack.add(_TermFrame(arc.target, frame.output + arc.output));
      }
    }
    return results;
  }

  /// Serializes FST into output stream.
  void serialize(IndexOutput out) {
    // Assign IDs in the former recursive preorder, using identity for the
    // reachable graph. Push each child in reverse order for deterministic IDs.
    final stateList = <FstState>[];
    final stateIdMap = Map<FstState, int>.identity();
    final stack = <FstState>[root];
    while (stack.isNotEmpty) {
      final state = stack.removeLast();
      if (stateIdMap.containsKey(state)) continue;
      stateIdMap[state] = stateList.length;
      stateList.add(state);
      for (var i = state.arcs.length - 1; i >= 0; i--) {
        stack.add(state.arcs[i].target);
      }
    }

    out.writeVInt(stateList.length);
    for (final s in stateList) {
      out.writeByte(s.isFinal ? 1 : 0);
      out.writeVLong(s.finalOutput);
      out.writeVInt(s.arcs.length);
      for (final arc in s.arcs) {
        out.writeByte(arc.label);
        out.writeVLong(arc.output);
        out.writeVInt(stateIdMap[arc.target]!);
      }
    }
  }

  /// Deserializes one dictionary record, rejecting malformed local structure
  /// before publishing a root. The caller owns any bytes following the record.
  static Fst deserialize(IndexInput inp) {
    int readByte() {
      if (inp.remaining <= 0) {
        throw const FormatException('Truncated FST record');
      }
      return inp.readByte();
    }

    // The writer uses canonical unsigned base-128 groups. State/arc counts
    // are 32-bit; nonnegative native int outputs fit in nine 7-bit groups.
    int readUnsigned(int groups, {bool word32 = false}) {
      var value = 0;
      var factor = 1;
      for (var i = 0; i < groups; i++) {
        final byte = readByte();
        final digit = byte & 0x7f;
        if (word32 && i == 4 && digit > 15) {
          throw const FormatException('FST count exceeds 32 bits');
        }
        value += digit * factor;
        if ((byte & 0x80) == 0) {
          if (i > 0 && digit == 0) {
            throw const FormatException('Noncanonical FST integer');
          }
          return value;
        }
        if (i + 1 < groups) factor *= 128;
      }
      throw const FormatException('FST integer exceeds supported range');
    }

    int readCount() => readUnsigned(5, word32: true);
    int readOutput() => readUnsigned(9);

    final count = readCount();
    // Each state takes at least a marker, a final weight and an arc count.
    // Tie allocation to the available record bytes, not an unchecked count.
    if (count < 1 || count > inp.remaining ~/ 3) {
      throw const FormatException('Invalid FST state count');
    }
    final states = List<FstState>.generate(count, (_) => FstState());
    final targets = List<List<int>>.generate(count, (_) => <int>[]);
    final incoming = List<int>.filled(count, 0);

    for (var i = 0; i < count; i++) {
      final s = states[i];
      final marker = readByte();
      if (marker != 0 && marker != 1) {
        throw const FormatException('Invalid FST final marker');
      }
      s.isFinal = marker == 1;
      s.finalOutput = readOutput();
      if (!s.isFinal && s.finalOutput != 0) {
        throw const FormatException('Nonfinal FST state has a final weight');
      }
      final numArcs = readCount();
      if (numArcs > 256 || numArcs > inp.remaining ~/ 3) {
        throw const FormatException('Invalid FST arc count');
      }
      var previous = -1;
      for (var a = 0; a < numArcs; a++) {
        final label = readByte();
        if (label <= previous) {
          throw const FormatException('FST labels must strictly increase');
        }
        previous = label;
        final output = readOutput();
        final targetIdx = readCount();
        if (targetIdx >= count) {
          throw const FormatException('FST target outside state table');
        }
        targets[i].add(targetIdx);
        incoming[targetIdx]++;
        // Wire order has already been checked, so no repeated sort or
        // duplicate-label replacement is necessary.
        s.arcs.add(FstArc(label: label, target: states[targetIdx], output: output));
      }
    }

    // Visit from the designated root in topological order. Unreachable
    // records or directed cycles cannot be consumed by this rooted walk.
    if (incoming[0] != 0) {
      throw const FormatException('FST root has an incoming arc');
    }
    final ready = <int>[0];
    final maxPrefix = List<int>.filled(count, 0);
    for (var next = 0; next < ready.length; next++) {
      final id = ready[next];
      final state = states[id];
      if (state.isFinal && maxPrefix[id] + state.finalOutput < maxPrefix[id]) {
        throw const FormatException('FST path output exceeds native integer range');
      }
      for (var a = 0; a < targets[id].length; a++) {
        final target = targets[id][a];
        final weight = maxPrefix[id] + state.arcs[a].output;
        if (weight < maxPrefix[id]) {
          throw const FormatException('FST path output exceeds native integer range');
        }
        if (weight > maxPrefix[target]) maxPrefix[target] = weight;
        incoming[target]--;
        if (incoming[target] == 0) ready.add(target);
      }
    }
    if (ready.length != count) {
      throw const FormatException('FST contains a cycle or unreachable state');
    }
    return Fst(states[0]);
  }
}
