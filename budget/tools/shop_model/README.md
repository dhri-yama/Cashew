# Shop model

Makes `assets/shop-model/shop-model.bin`, which guesses the type of a shop from
its name. The app uses it in `lib/struct/bankMessages/shopModel.dart`.

It is a linear classifier over hashed character n-grams, trained on the names of
Indian places from [Overture Maps](https://overturemaps.org) (CDLA Permissive
2.0) and on made-up names of people, which it should not guess.

In this folder (`pip install pyarrow numpy scipy faker`):

    python find_places.py && python download_places.py
    python prepare.py && python train.py && python evaluate.py
    python export.py <shop-model.bin> <shop_model_expected.json>

The scripts leave `rg.json`, `in.parquet`, `d.pkl` and `m16.npz` here, which are
git-ignored.
The threshold of 0.6 in the app was chosen on the "dev" names, not the test names.
