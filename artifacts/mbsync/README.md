mbsync (isync) prebuilt for the phone

Built on the Moto G8 Power (Termux) by scripts/install/install-mbsync.sh:

  isync          submodules/isync at v1.5.1-14-g8a1ccdb
                 + patches/isync-android.patch
                 ./configure --prefix=$HOME/.local --with-sasl --with-ssl --with-zlib
  libxoauth2.so  cyrus-sasl-xoauth2 (moriyoshi/cyrus-sasl-xoauth2), built on the phone

Target: aarch64 / Android 30 (Termux, bionic), built with Termux clang.

Install (if the on-phone build ever fails):

  scp -P 8022 mbsync      rvs@192.168.15.188:.local/bin/mbsync
  scp -P 8022 libxoauth2.so rvs@192.168.15.188:.termux_shared/sasl2/libxoauth2.so

  (the phone paths are $HOME/.local/bin/mbsync and
   $PREFIX/lib/sasl2/libxoauth2.so, $PREFIX = /data/data/com.termux/files/usr)

scripts/install/install-mbsync.sh falls back to these files automatically when
the build on the phone fails.

sha256:
  f74bcc766d1b4296e4fbbd9de12d4c62ac5d0efac556efbc02bf26ea9a60b755  mbsync
  04190dd2955483a248bb17ce3d30b26911f4d7e1fc709deddf4fa2ec81a60210  libxoauth2.so
