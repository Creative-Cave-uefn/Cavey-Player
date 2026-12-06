import importlib.util
import sys
import types
import unittest
from Crypto.Cipher import Blowfish

class JavaCipher:
    @staticmethod
    def getInstance(name):
        assert name == "Blowfish/CBC/NoPadding"
        return JavaCipher()
    def init(self, mode, key, iv):
        self.cipher = Blowfish.new(key, Blowfish.MODE_CBC, iv)
    def doFinal(self, data):
        return self.cipher.decrypt(data)

def jclass(name):
    if name == "javax.crypto.Cipher":
        return JavaCipher
    if name == "javax.crypto.spec.SecretKeySpec":
        return lambda key, algorithm: key
    if name == "javax.crypto.spec.IvParameterSpec":
        return lambda iv: iv
    raise ValueError(name)

sys.modules["java"] = types.SimpleNamespace(jclass=jclass)
spec = importlib.util.spec_from_file_location("deezer_bridge", "tool/android/deezer_bridge.py")
bridge = importlib.util.module_from_spec(spec)
spec.loader.exec_module(bridge)

class DeezerCipherTest(unittest.TestCase):
    def test_key_uses_ascii_md5_digits(self):
        import hashlib
        digest = hashlib.md5(b"3135556").hexdigest().encode("ascii")
        expected = bytes(digest[i] ^ digest[i + 16] ^ b"g4el58wc0zvf9na1"[i] for i in range(16))
        self.assertEqual(bridge._calcbfkey(3135556), expected)

    def test_stripes_and_partial_tail(self):
        key = bridge._calcbfkey(3135556)
        original = bytes(range(256)) * 27 + b"tail"
        encrypted = bytearray()
        for index, start in enumerate(range(0, len(original), 2048)):
            chunk = original[start:start + 2048]
            if index % 3 == 0 and len(chunk) == 2048:
                chunk = Blowfish.new(key, Blowfish.MODE_CBC, bytes(range(8))).encrypt(chunk)
            encrypted.extend(chunk)
        self.assertEqual(bridge._bf_cbc_stripe_decrypt(bytes(encrypted), key), original)

if __name__ == "__main__":
    unittest.main()
