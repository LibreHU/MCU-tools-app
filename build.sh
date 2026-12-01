#!/bin/sh
# Build de JacMCU sans Gradle : clang (jacbridge) + aapt2 + javac + d8/dx + jarsigner -> out/JacMCU.apk
# Avec un SDK Android : ANDROID_HOME (build-tools + platforms/android-28) suffit.
# Sinon : ANDROID_JAR=.../android.jar  AAPT2=.../aapt2  et  D8=.../d8  ou  DX_JAR=.../dx.jar
# Signature : KEYSTORE (defaut ./jacmcu.keystore, cree au besoin, non versionne), mot de passe KS_PASS (defaut android),
# alias KS_ALIAS (defaut jacmcu). La CI le signe ensuite avec la cle des applis LibreHU 2026 (tools/ci/sign_apps_key_2026.sh).
set -e
cd "$(dirname "$0")"
# Versionnement derive de git : code = nombre de commits (monotone), nom = dernier tag + distance.
# Surchargeable par les variables d'environnement VERSION_CODE / VERSION_NAME.
VERSION_CODE=${VERSION_CODE:-$(git rev-list --count HEAD 2>/dev/null || echo 1)}
VERSION_NAME=${VERSION_NAME:-$(git describe --tags --always --dirty --exclude 'latest-*' --exclude 'build-*' 2>/dev/null || echo 0.0.0)}
echo "Version : $VERSION_NAME (code $VERSION_CODE)"

if [ -n "$ANDROID_HOME" ]; then
	BT=$(ls -d "$ANDROID_HOME"/build-tools/* 2>/dev/null | sort -V | tail -n1)
	: "${ANDROID_JAR:=$ANDROID_HOME/platforms/android-28/android.jar}"
	: "${AAPT2:=$BT/aapt2}"
	[ -z "$DX_JAR" ] && : "${D8:=$BT/d8}"
	[ -x "$BT/apksigner" ] && APKSIGNER=$BT/apksigner
fi
for v in ANDROID_JAR AAPT2; do eval "x=\$$v"; [ -e "$x" ] || { echo "$v introuvable ($x)"; exit 1; }; done

OUT=out
rm -rf $OUT; mkdir -p $OUT/classes $OUT/stage/lib/arm64-v8a $OUT/stage/lib/armeabi-v7a

# Deux ABI dans l'APK : Android installe celle de l'appareil (arm64-v8a sur un systeme 64 bits, armeabi-v7a sur un 32 bits).
echo "[1/6] jacbridge (aarch64 + armv7)"
clang --target=aarch64-linux-gnu -O2 -ffreestanding -fno-stack-protector -nostdlib -static -fno-builtin \
      -fuse-ld=lld -Wl,-e,_start -o $OUT/stage/lib/arm64-v8a/libjacbridge.so native/jacbridge.c
# armv7 : mode ARM (r7 libre pour le numero d'appel systeme), sans instruction flottante ni NEON (tout processeur ARMv7).
clang --target=armv7a-linux-gnueabi -marm -mfloat-abi=soft -O2 -ffreestanding -fno-stack-protector -nostdlib -static \
      -fno-builtin -fuse-ld=lld -Wl,-e,_start -o $OUT/stage/lib/armeabi-v7a/libjacbridge.so native/jacbridge.c

echo "[2/6] ressources"
"$AAPT2" compile --dir res -o $OUT/res.zip
"$AAPT2" link -I "$ANDROID_JAR" --manifest AndroidManifest.xml -o $OUT/base.apk $OUT/res.zip \
	--min-sdk-version 28 --target-sdk-version 28 --version-code "$VERSION_CODE" --version-name "$VERSION_NAME"

echo "[3/6] javac"
javac -nowarn -Xlint:-options -encoding UTF-8 -source 8 -target 8 -bootclasspath "$ANDROID_JAR" \
	-d $OUT/classes $(find src -name '*.java')

echo "[4/6] dex"
if [ -n "$D8" ]; then
	"$D8" --release --min-api 23 --lib "$ANDROID_JAR" --output $OUT/stage $(find $OUT/classes -name '*.class')
else
	java -jar "$DX_JAR" --dex --min-sdk-version=28 --output=$OUT/stage/classes.dex $OUT/classes
fi

echo "[5/6] assemblage"
python3 apkpack.py merge $OUT/base.apk $OUT/unsigned.apk $OUT/stage

echo "[6/6] signature"
KEYSTORE=${KEYSTORE:-jacmcu.keystore}
KS_PASS=${KS_PASS:-android}
KS_ALIAS=${KS_ALIAS:-jacmcu}
[ -f "$KEYSTORE" ] || keytool -genkeypair -keystore "$KEYSTORE" -alias "$KS_ALIAS" -keyalg RSA -keysize 2048 -validity 10000 \
	-storepass "$KS_PASS" -keypass "$KS_PASS" -dname "CN=JacMCU, O=Dok-T" 2>/dev/null
if [ -n "$APKSIGNER" ]; then
	python3 apkpack.py align $OUT/unsigned.apk $OUT/aligned.apk
	"$APKSIGNER" sign --ks "$KEYSTORE" --ks-pass "pass:$KS_PASS" --out $OUT/JacMCU.apk $OUT/aligned.apk
else
	jarsigner -keystore "$KEYSTORE" -storepass "$KS_PASS" -sigalg SHA256withRSA -digestalg SHA-256 \
		$OUT/unsigned.apk "$KS_ALIAS" >/dev/null
	python3 apkpack.py align $OUT/unsigned.apk $OUT/JacMCU.apk
fi
ls -l $OUT/JacMCU.apk
