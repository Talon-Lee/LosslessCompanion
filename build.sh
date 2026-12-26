#!/bin/sh
# Makes the Windows app in out/LosslessCompanion. Works on Linux as well; native/build.sh makes lcaudio.dll first.
set -e
cd "$(dirname "$0")"
export AVALONIA_TELEMETRY_OPTOUT=1 DOTNET_CLI_TELEMETRY_OPTOUT=1
rm -rf out/LosslessCompanion
dotnet publish src/App/LosslessCompanion.csproj -f net10.0-windows10.0.19041.0 -c Release -v q --nologo -o out/LosslessCompanion
du -sh out/LosslessCompanion
mkdir -p out/LosslessCompanion/licenses && cp setup/licenses/* out/LosslessCompanion/licenses/
VERSION=$(sed -n 's/.*<Version>\(.*\)<\/Version>.*/\1/p' src/App/LosslessCompanion.csproj)
(cd setup && makensis -V2 -DVERSION=$VERSION -DSOURCE=../out/LosslessCompanion -DOUTPUT=../out/LosslessCompanion-$VERSION-Setup.exe setup.nsi)
ls -la out/*.exe
