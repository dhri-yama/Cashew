import 'dart:math';
import 'dart:typed_data';

import 'package:budget/struct/bankMessages/knownShops.dart';
import 'package:flutter/services.dart';

// Guesses the type of a shop from its name alone, for shops that are not in
// knownShops.dart. Runs on the phone. Made by tools/shop_model, which has to
// split names into features in exactly the same way.

const int _buckets = 1 << 18;
const double _minimumConfidence = 0.5;

/// In the model's order. Null is anything that isn't a shop with a clear type,
/// such as a person.
const List<ShopType?> _labels = [
  null,
  ShopType.tea,
  ShopType.dining,
  ShopType.groceries,
  ShopType.shopping,
  ShopType.transit,
  ShopType.travel,
  ShopType.entertainment,
  ShopType.health,
  ShopType.beauty,
  ShopType.bills,
];

const int _hashStart = 2166136261;
int _hash(int hash, int next) => ((hash ^ next) * 16777619) & 0xFFFFFFFF;

class ShopModel {
  ShopModel(ByteData data)
      : _scale = data.getFloat32(0, Endian.little),
        _biases = [
          for (int i = 0; i < _labels.length; i++)
            data.getFloat32(4 + 4 * i, Endian.little)
        ],
        _weights = data.buffer.asInt8List(
            data.offsetInBytes + 4 + 4 * _labels.length,
            _buckets * _labels.length);

  final double _scale;
  final List<double> _biases;
  final Int8List _weights;

  static ShopModel? _loaded;
  static Future<ShopModel> load() async => _loaded ??=
      ShopModel(await rootBundle.load("assets/shop-model/shop-model.bin"));

  /// The most likely type and its probability
  (ShopType?, double) classify(String payee) {
    List<int> text = " ${lettersOf(payee)} ".codeUnits;
    List<int> sums = List.filled(_labels.length, 0);
    int count = 0;
    void add(int hash) {
      int row = ((hash ^ (hash >> 16)) & (_buckets - 1)) * _labels.length;
      for (int label = 0; label < sums.length; label++)
        sums[label] += _weights[row + label];
      count++;
    }

    // Pieces of 3 to 6 letters
    for (int start = 0; start < text.length; start++) {
      int hash = _hashStart;
      for (int i = 0; i < 6 && start + i < text.length; i++) {
        hash = _hash(hash, text[start + i]);
        if (i >= 2) add(hash);
      }
    }
    // Whole words, and each word with the one before it
    int previous = 0;
    int word = _hashStart + 1;
    for (int letter in text.skip(1)) {
      if (letter != 32) {
        word = _hash(word, letter);
        continue;
      }
      add(word);
      if (previous != 0) add(_hash(previous, word));
      previous = (word * 31) & 0xFFFFFFFF;
      word = _hashStart + 1;
    }
    double scale = _scale / sqrt(max(count, 1));
    List<double> odds = [
      for (int label = 0; label < sums.length; label++)
        exp(sums[label] * scale + _biases[label])
    ];
    int best = 0;
    for (int label = 1; label < odds.length; label++)
      if (odds[label] > odds[best]) best = label;
    return (_labels[best], odds[best] / odds.reduce((a, b) => a + b));
  }

  /// Null if it isn't sure enough to be useful
  (ShopType, double)? guess(String payee) {
    if (lettersOf(payee).length < 4) return null;
    var (type, confidence) = classify(payee);
    return type == null || confidence < _minimumConfidence
        ? null
        : (type, confidence);
  }
}
