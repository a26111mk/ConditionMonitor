# 第三者依存関係と素材

- [Pillow](https://github.com/python-pillow/Pillow/blob/main/LICENSE)（Python、必須）: HPND系。ソースやバイナリを再配布する場合は、著作権・許諾表示など利用版の条件を確認する。
- [python-evdev](https://github.com/gvalkov/python-evdev/blob/main/LICENSE)（Linuxタッチ入力、任意）: BSD-3-Clause。再配布時は著作権表示、条件、免責条項等の保持が必要。
- Apple SDK・フレームワークはAppleの条件に従う。SDKを本リポジトリに同梱しない。
- 日本語表示に使うOS付属フォントは利用者の環境から読み込む。フォント自体は同梱しない。配布する場合は各フォントの条件を確認する。

依存ライブラリのソース・バイナリ、画像、外部フォント、実機写真は本リポジトリに同梱していない。依存バージョンは固定されていないため、実際に導入・再配布する版とその派生依存の条件を確認する。Appleのシステムアイコンは実行環境から利用する。
