import test from 'node:test'
import assert from 'node:assert/strict'
import { calculate, parseAmount } from '../src/lib/calculate.mjs'

test('앱 스크린샷의 평단가, 수량과 매수금액', () => {
  const result = calculate('average-price', ['60,405,000', '0.04', '59,000,000', '0.02'])
  assert.deepEqual(
    result.map((row) => row[1]),
    ['59,936,666원', '0.06개', '3,596,200원'],
  )
})
test('소수 단가와 수량을 정확하게 더한다', () => {
  const result = calculate('average-price', ['0.00000001', '0.1', '0.00000004', '0.2'])
  assert.equal(result[0][1], '0.00000003원')
  assert.equal(result[1][1], '0.3개')
})
test('손익과 수익률의 부호 및 보합', () => {
  assert.deepEqual(
    calculate('profit', ['20000', '19000', '3']).map((row) => row[1]),
    ['-5%', '-3,000원', '57,000원'],
  )
  assert.equal(calculate('profit', ['0.1', '0.1', '1'])[0][1], '0%')
  assert.equal(calculate('profit', ['300', '301', '10'])[0][1], '0.33%')
})
test('선물 모의계좌의 롱·숏과 1배 예외', () => {
  for (const [direction, expected] of [
    ['long', '54,000,000원'],
    ['short', '66,000,000원'],
  ]) {
    const result = calculate('liquidation', ['60000000', '300000', '10'], direction)
    assert.equal(result[0][1], expected)
    assert.equal(result[1][1], '0.05개')
  }
  assert.equal(calculate('liquidation', ['60000000', '300000', '1'])[0][1], '해당 없음')
})
test('수량을 소수점 8자리에서 내리고 최소 거래금액과 레버리지 한도를 적용한다', () => {
  const result = calculate('liquidation', ['300000000', '1000', '2'])
  assert.equal(result[1][1], '0.00000666개')
  assert.equal(result[0][1], '149,849,849원')
  assert.throws(() => calculate('liquidation', ['300000000', '500', '1']), /500/)
  for (const input of ['101', '2.5'])
    assert.throws(() => calculate('liquidation', ['50000', '1000', input]), /레버리지/)
})
test('잘못된 금액과 수량은 계산하지 않는다', () => {
  for (const raw of ['', '0', '0.0', '1,00', '1e5', '-2', 'NaN', '0.000000001', '100원'])
    assert.throws(() => parseAmount(raw))
})
