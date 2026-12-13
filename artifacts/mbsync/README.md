mbsync (isync) prebuilt for the phone

Built on the Moto G8 Power (Termux) by scripts/setup/install-mbsync.sh:

  isync          submodules/isync at v1.5.1-13-ge8a7163
                 + patches/isync-android.patch
                 ./configure --prefix=$HOME/.local --with-sasl --with-ssl --with-zlib
  libxoauth2.so  cyrus-sasl-xoauth2 (moriyoshi/cyrus-sasl-xoauth2), built on the phone

Target: aarch64 / Android 30 (Termux, bionic), built with Termux clang.

Install (if the on-phone build ever fails):

  scp -P 8022 mbsync      rvs@192.168.15.188:.local/bin/mbsync
  scp -P 8022 libxoauth2.so rvs@192.168.15.188:.termux_shared/sasl2/libxoauth2.so

  (the phone paths are $HOME/.local/bin/mbsync and
   $PREFIX/lib/sasl2/libxoauth2.so, $PREFIX = /data/data/com.termux/files/usr)

scripts/setup/install-mbsync.sh falls back to these files automatically when
the build on the phone fails.

sha256:
  a42a230b6695c5f1ad7351b34c23dac846174c38c48b77d95545dd9af228fc67  mbsync
  04190dd2955483a248bb17ce3d30b26911f4d7e1fc709deddf4fa2ec81a60210  libxoauth2.so
