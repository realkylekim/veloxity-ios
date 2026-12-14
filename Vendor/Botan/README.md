Botan 3.14.1, BSD-2-Clause. Keep the accompanying license with redistributions.
https://botan.randombit.net/releases/Botan-3.14.1.tar.xz
SHA256 5b85cba0f014d344eb8e9919aee0a3bdc31e16acb05816410025be9bee1e0930
Recreate this unmodified amalgamation from that archive using
`python3 configure.py --os=ios --cpu=generic --cc=clang --minimized-build --enable-modules=xts,aes,serpent,twofish --amalgamation`.
