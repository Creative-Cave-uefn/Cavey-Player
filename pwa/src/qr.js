import jsQR from 'jsqr'

// Decode in memory. The image never leaves the device.
export async function readCode(file) {
  const img = new Image()
  img.src = URL.createObjectURL(file)
  try {
    await img.decode()
    const canvas = document.createElement('canvas')
    const ratio = Math.min(1,2048 / Math.max(img.naturalWidth,img.naturalHeight))
    canvas.width = Math.round(img.naturalWidth * ratio)
    canvas.height = Math.round(img.naturalHeight * ratio)
    const ctx = canvas.getContext('2d',{willReadFrequently:true})
    ctx.drawImage(img,0,0,canvas.width,canvas.height)
    const data = ctx.getImageData(0,0,canvas.width,canvas.height)
    const result = jsQR(data.data,data.width,data.height)
    canvas.width = canvas.height = 1
    if (!result?.data?.startsWith('caveypair:')) throw new Error('Не удалось найти QR-код Cavey.')
    return result.data
  } finally { URL.revokeObjectURL(img.src) }
}
