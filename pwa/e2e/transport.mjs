import {server} from './fixture.mjs'

export async function mockTransport(page,fetch){
  // Install a test transport before the application starts. WebKit service
  // workers can bypass protocol-level Playwright routing. Never use a real
  // deployment URL in this suite, even for fabricated credentials.
  await page.exposeFunction('fixtureFetch',async (url,options)=>{
    const response = await fetch(url,options)
    return {status:response.status,headers:Object.fromEntries(response.headers),
      body:Buffer.from(await response.arrayBuffer()).toString('base64')}
  })
  await page.addInitScript(({server})=>{
    const real=window.fetch
    window.fetch=async (url,init={})=>{
      url=String(url)
      if (url.startsWith(location.origin + '/') || url.startsWith('blob:')) return real(url,init)
      if (url !== server && !url.startsWith('https://www.googleapis.com/')) throw new Error('Unexpected origin')
      if (!navigator.onLine || init.signal?.aborted) throw new DOMException('Offline','AbortError')
      const {signal,...options}=init
      const {status,headers,body}=await window.fixtureFetch(url,options)
      return new Response(Uint8Array.from(atob(body),c=>c.charCodeAt(0)),{status,headers})
    }
  },{server})
}
