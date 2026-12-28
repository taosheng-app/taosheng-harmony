import test from 'node:test'
import assert from 'node:assert/strict'
import { arkts } from './arkts.mjs'

const { ShellSpacing: spacing } = arkts('common/ShellSpacing', ['ShellSpacing'])
const { DiarySections } = arkts('features/timeline/DiarySections', ['DiarySections'])
const sections = (...args) => [...DiarySections.order(...args)]

test('日历始终在最前，空白日期和只有原话的日期不显示生成卡片', () => {
  assert.deepEqual(sections(true,false,0,0), ['strip','empty'])
  assert.deepEqual(sections(false,false,0,0), ['strip'])
})

test('清理原话后仍显示已生成的卡片，有回顾时不重复引导生成', () => {
  assert.deepEqual(sections(true,false,0,1), ['strip','cards'])
  assert.deepEqual(sections(false,true,0,0), ['strip','review'])
  assert.deepEqual(sections(false,true,3,1), ['strip','review','cards'])
  assert.deepEqual(sections(false,false,3,0), ['strip','makeReview','cards'])
})

test('系统栏差异只在安全范围内补偿，键盘弹出不保留底栏空位', () => {
  assert.equal(spacing.titlePadding(39)+39,spacing.titlePadding(48)+48)
  assert.equal(spacing.titlePadding(0),22)
  assert.equal(spacing.titlePadding(60),12)
  assert.equal(spacing.dockMargin(19)+19,spacing.dockMargin(27)+27)
  assert.equal(spacing.dockMargin(40),6)
  assert.equal(spacing.contentBottom(14,false),76)
  assert.equal(spacing.contentBottom(6,false),68)
  assert.equal(spacing.contentBottom(14,true),0)
})
