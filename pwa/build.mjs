import {build} from 'esbuild'
import {cp, copyFile, mkdir, readFile, readdir, rm} from 'node:fs/promises'
import {createHash} from 'node:crypto'
import {fileURLToPath} from 'node:url'

process.chdir(fileURLToPath(new URL('.', import.meta.url)))
const gateway = process.env.CAVEY_GATEWAY_URL || ''
if (gateway && !/^https:\/\/script\.google\.com\/macros\/s\/[\w-]+\/exec$/.test(gateway)) {
  throw new Error('Invalid CAVEY_GATEWAY_URL')
}
await rm('dist',{recursive:true,force:true})
await mkdir('dist')
await cp('public','dist',{recursive:true})
for (const name of ['GolosText-Regular.ttf','GolosText-Medium.ttf','GolosText-SemiBold.ttf',
  'GolosText-Bold.ttf','Unbounded-Bold.ttf','OFL-golostext.txt','OFL-unbounded.txt']) {
  await copyFile('../assets/fonts/' + name, 'dist/' + name)
}
const config = {bundle:true, minify:true, platform:'browser', target:'safari16', legalComments:'inline'}
await build({...config,entryPoints:['src/process.js'],outfile:'dist/process.js'})
// Emit the metadata parsers in one lazy module. Otherwise the worker must
// request dozens of tiny format-specific chunks before it can activate.
await build({...config,format:'esm',outfile:'dist/metadata.js',
  stdin:{contents:"export {parseBlob} from 'music-metadata'",resolveDir:process.cwd()}})
await build({...config, outdir:'dist', entryPoints:{app:'src/main.js'}, format:'esm',
  plugins:[{name:'metadata',setup(b) {
    b.onResolve({filter:/^music-metadata$/},() => ({path:'./metadata.js',external:true}))
  }}],
  splitting:true, chunkNames:'mod-[hash]', define:{__GATEWAY__:JSON.stringify(gateway)}})
const files = (await readdir('dist')).sort()
const digest = createHash('sha256')
for (const name of files) digest.update(name).update(await readFile('dist/' + name))
for (const name of ['src/sw.js','src/ranges.js']) digest.update(await readFile(name))
const version = digest.digest('hex').slice(0,16)
await build({...config,entryPoints:['src/sw.js'],outfile:'dist/sw.js',
  define:{__VERSION__:JSON.stringify(version),__ASSETS__:JSON.stringify(files)}})
console.log('Cavey PWA ' + version + ' • ' + files.length + ' offline assets • ' + (gateway ? 'pinned' : 'custom') + ' gateway')
