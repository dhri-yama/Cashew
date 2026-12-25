# Shop model

Makes `assets/shop-model/shop-model.bin`, which guesses the type of a shop from
its name. The app uses it in `lib/struct/bankMessages/shopModel.dart`, for names
that `knownBrands.dart` and `knownShops.dart` don't recognise.

It is a linear classifier over hashed pieces of a name and whole words, trained on
- the names of Indian places from [Overture Maps](https://overturemaps.org)
  (CDLA Permissive 2.0), without those whose type looks wrong (`clean.py`)
- shop names made up from words in several Indian languages (`shop_words.py`)
- made-up names of people, which it should not guess.

In this folder (`pip install pyarrow numpy numba faker`):

    python find_places.py && python download_places.py
    python prepare.py && python clean.py && python train.py
    python export.py ../../assets/shop-model/shop-model.bin ../../test/bankMessages/data/shop_model_expected.json
    python evaluate.py all

`names_dev.csv` and `names_test.csv` are payee names written separately from the
brand list and the training words. The settings and the threshold of 0.5 in the app
were chosen on the first; keep the second for the final score. Both are made up in
the style of bank messages, not taken from real ones.

The model has no type for investments, cash and education, which only the built-in
list recognises. Loans, insurance, investments, schools and courses used to count as
"other" in both files.

Other data looked at in December 2026:
- `knownNames.dart` is mostly from the brands sold in India in
  [name-suggestion-index](https://github.com/osmlab/name-suggestion-index) (BSD).
- General words in `knownShops.dart`, with their usual misspellings ("GERNAL STORE",
  "CHIKEN CENTER"), were picked by hand from the common phrases of Indian merchant
  names in `siddu1419/merchantdb-data` on Hugging Face. It has no types.
- The labelled Indian bank transactions on Hugging Face are made up, or have few
  different shops.

The other files the scripts leave here are git-ignored.
