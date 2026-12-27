# Raspberry Piセットアップ

Python 3、Pillow、対応フレームバッファと必要なフォントを利用する。任意のタッチ入力にはevdevが必要。OS・ドライバー・依存バージョンを固定した再現テストは未実施。隔離された試験ネットワークと架空データのみで利用する。

```sh
cd raspberry_pi
python3 -m venv .venv
. .venv/bin/activate
pip install -r requirements.txt
cp config.example.json config.json
chmod 600 config.json
```

利用者が独立したランダムトークン（例: `openssl rand -hex 24`）を生成し、`config.json` のプレースホルダーに設定する。トークンや設定を公開しない。画面デバイス・回転は機器ごとに設定する。`./scripts/start.sh` で起動。mock backendは実機なしでPNGに描画できるが、サーバー起動はネットワーク待受を伴うため隔離環境のみで試す。

`python3 -m unittest discover -s tests -v` で19テスト。表示のみなら `-p 'test_renderer.py'`。systemd例は `scripts/conditionmonitor-nametag.service`：ユーザーと絶対パスを自身の環境に変更し、権限・デバイスを確認したうえで登録する。例はコンソール切替を行わないため、画面の上書きが起きる環境もある。実機を自動変更しない。

名札通信は固定の架空データのみ。HTTPでは認証トークンも平文となるため、実運用トークンは使用せず隔離ネットワークでのみ試験する。iPhone側の手動・自動・復旧送信を含め、Piへの実データ転送はサポートしない。
