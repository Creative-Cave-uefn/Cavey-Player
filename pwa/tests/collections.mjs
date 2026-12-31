import {test} from 'node:test'
import assert from 'node:assert/strict'
import {collectionRows} from '../src/collections.js'

const songs=[{id:'one',artist:'Группа',album:'Тест 11',addedAt:4},{id:'two',artist:'Группа',album:'Тест 2',addedAt:3}]
const lib={playlists:[{name:'Один',id:'a',mine:true,createdAt:5},{name:'Два',id:'b',mine:false,createdAt:2}]}
const ctx={lib,albums:songs.map(t=>[t]),artists:[songs],history:[{trackId:'two',at:10}],
  visits:[{type:'playlist',id:'b',at:30},{type:'track',id:'one',at:20}]}
const rows=mediaView=>collectionRows({...ctx,mediaView}).map(r=>r.id)
test('Vertical browser combines collections, playlist visits and recent plays without changing the catalog',()=>{
  assert.deepEqual(rows({}),['b','one','Группа','two','a'])
  assert.deepEqual(rows({filter:'playlist',mine:true}),['a'])
  assert.deepEqual(rows({filter:'playlist',mine:false}),['b'])
  assert.deepEqual(rows({filter:'artist'}),['Группа'])
  assert.deepEqual(rows({filter:'album',sort:'added'}),['one','two'])
  assert.deepEqual(rows({filter:'album',sort:'title'}),['two','one'])
  assert.deepEqual(lib.playlists.map(p=>p.id),['a','b'])
})
