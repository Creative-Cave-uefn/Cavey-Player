// Silence is enough to check actual decoding, position and track transitions.
export function silent(seconds) {
  const length = seconds * 16000
  const b = Buffer.alloc(44+length)
  b.write('RIFF',0)
  b.writeUInt32LE(36+length,4)
  b.write('WAVEfmt ',8)
  b.writeUInt32LE(16,16)
  b.writeUInt16LE(1,20)
  b.writeUInt16LE(1,22)
  b.writeUInt32LE(8000,24)
  b.writeUInt32LE(16000,28)
  b.writeUInt16LE(2,32)
  b.writeUInt16LE(16,34)
  b.write('data',36)
  b.writeUInt32LE(length,40)
  return b
}
