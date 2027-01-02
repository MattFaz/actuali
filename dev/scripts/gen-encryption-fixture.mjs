// scripts/gen-encryption-fixture.mjs
// Generates a known-good encryption fixture mirroring Actual's E2EE key derivation.
// Run from the repo root:
//   node dev/scripts/gen-encryption-fixture.mjs > Actuali/ActualiTests/Fixtures/encryption-key-fixture.json
// With an iteration count, the test message also carries the `kdf` object that Actual 27.1.0 stores:
//   node dev/scripts/gen-encryption-fixture.mjs 220000 > Actuali/ActualiTests/Fixtures/encryption-key-fixture-220000.json
import crypto from 'node:crypto';

const password = 'correct horse battery staple';
const keyId = '11111111-1111-1111-1111-111111111111';
const salt = crypto.randomBytes(32).toString('base64');

// No count is a key from before 27.1.0: 10,000 iterations and no `kdf`.
const kdf = process.argv[2] && {
  algorithm: 'pbkdf2-sha512',
  iterations: Number(process.argv[2]),
};

// CRITICAL: salt fed to PBKDF2 is the UTF-8 bytes of the base64 string (Buffer.from(salt)).
const derivedKey = crypto.pbkdf2Sync(
  Buffer.from(password, 'utf8'),
  Buffer.from(salt),          // <-- utf8 bytes of the base64 string, NOT base64-decoded
  kdf?.iterations ?? 10000,
  32,
  'sha512',
);

// Build the "test" message the way Actual does: encrypt a random payload, strip the auth tag.
const iv = crypto.randomBytes(12);
const cipher = crypto.createCipheriv('aes-256-gcm', derivedKey, iv);
const testPlaintext = crypto.randomBytes(32);
const ct = Buffer.concat([cipher.update(testPlaintext), cipher.final()]);
const authTag = cipher.getAuthTag();

const fixture = {
  password,
  wrongPassword: 'incorrect password',
  salt,
  keyId,
  derivedKeyBase64: derivedKey.toString('base64'),
  test: JSON.stringify({
    value: ct.toString('base64'),
    meta: {
      keyId,
      algorithm: 'aes-256-gcm',
      iv: iv.toString('base64'),
      authTag: authTag.toString('base64'),
    },
    ...(kdf && { kdf }),
  }),
};
process.stdout.write(JSON.stringify(fixture, null, 2) + '\n');
