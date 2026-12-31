// Safari probes media with Range: bytes=0-1 and later asks for open ranges.
export function mediaResponse(blob, range, head = false) {
  const size = blob.size
  const headers = {
    'Accept-Ranges':'bytes', 'Content-Type':blob.type || 'application/octet-stream',
    'Cache-Control':'private, no-store', 'Content-Length':String(size),
    'X-Content-Type-Options':'nosniff', 'Cross-Origin-Resource-Policy':'same-origin'
  }
  if (!range) return new Response(head ? null : blob, {headers})
  const match = /^bytes=(\d*)-(\d*)$/i.exec(range.trim())
  const start = match?.[1] ? Number(match[1]) : Math.max(0, size - Number(match?.[2]))
  const end = match?.[1] && match[2] ? Math.min(Number(match[2]), size - 1) : size - 1
  if (!match || !(start >= 0 && start <= end && start < size)) {
    return new Response(null, {status:416, headers:{'Content-Range':'bytes */' + size}})
  }
  headers['Content-Range'] = 'bytes ' + start + '-' + end + '/' + size
  headers['Content-Length'] = String(end - start + 1)
  return new Response(head ? null : blob.slice(start, end + 1), {status:206, headers})
}
