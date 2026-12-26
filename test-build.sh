#!/bin/sh
# The app and the check tool in one folder, as a ZIP for trying it on a PC: out/test.zip
set -e
cd "$(dirname "$0")"
export AVALONIA_TELEMETRY_OPTOUT=1 DOTNET_CLI_TELEMETRY_OPTOUT=1
rm -rf out/LosslessCompanion out/Check out/test.zip
dotnet publish src/App/LosslessCompanion.csproj -f net10.0-windows10.0.19041.0 -c Release -v q --nologo -o out/LosslessCompanion
dotnet publish tools/Check/Check.csproj -c Release -v q --nologo -o out/Check
mkdir -p out/LosslessCompanion/licenses && cp setup/licenses/* out/LosslessCompanion/licenses/
rm -rf out/LosslessCompanion-test && cp -r out/LosslessCompanion out/LosslessCompanion-test && cp out/Check/Check.* out/LosslessCompanion-test/
(cd out && zip -qr -6 test.zip LosslessCompanion-test)
sha256sum out/test.zip; ls -la out/test.zip
