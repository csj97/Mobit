import { Decimal } from 'decimal.js'

const Amount = Decimal.clone({ precision: 64 })
function display(value, unit = '원') {
  const digits = unit === '%' ? 2 : unit === '원' && value.abs().gte(1000) ? 0 : 8
  const rounded = value.toDecimalPlaces(digits, unit === '%' ? Decimal.ROUND_HALF_UP : Decimal.ROUND_DOWN)
  if (rounded.isZero() && !value.isZero())
    return '0.' + '0'.repeat(digits - 1) + '1' + unit + ' 미만' + (value.isNegative() ? ' 손실' : '')
  const [whole, part] = rounded.toFixed().split('.')
  return whole.replace(/\B(?=(\d{3})+(?!\d))/g, ',') + (part ? '.' + part : '') + unit
}
export function parseAmount(raw) {
  const text = raw.trim()
  if (!/^(?:\d{1,15}|\d{1,3}(?:,\d{3}){1,4})(?:\.\d{1,8})?$/.test(text))
    throw new Error('정수 15자리, 소수 8자리 이내의 숫자를 입력하세요.')
  const amount = new Amount(text.replaceAll(',', ''))
  if (!amount.gt(0)) throw new Error('0보다 큰 값을 입력하세요.')
  return amount
}
export function calculate(slug, inputs, side = 'long') {
  const amounts = inputs.map(parseAmount)
  if (slug === 'average-price') {
    const [price, held, extraPrice, extraQuantity] = amounts
    const total = price.mul(held).plus(extraPrice.mul(extraQuantity))
    const quantity = held.plus(extraQuantity)
    return [
      ['변경 후 평균 매수가', display(total.div(quantity))],
      ['총 보유 수량', display(quantity, '개')],
      ['총 매수금액', display(total)],
    ]
  }
  if (slug === 'profit') {
    const [price, sale, sold] = amounts
    const profit = sale.minus(price).mul(sold)
    return [
      ['예상 수익률', display(sale.minus(price).mul(100).div(price), '%')],
      ['예상 손익', display(profit)],
      ['총 매도금액', display(sale.mul(sold))],
    ]
  }
  if (slug !== 'liquidation' || !['long', 'short'].includes(side))
    throw new Error('계산 유형을 확인해 주세요.')
  const [price, margin, leverage] = amounts
  if (!leverage.isInteger() || leverage.gt(100))
    throw new Error('레버리지는 1부터 100까지 정수로 입력하세요.')
  const quantity = margin.mul(leverage).div(price).toDecimalPlaces(8, Decimal.ROUND_DOWN)
  const entry = price.mul(quantity)
  if (entry.lt(500)) throw new Error('수량 내림 후 거래금액이 500원 이상이어야 합니다.')
  const threshold = (side === 'long' ? entry.minus(margin) : entry.plus(margin)).div(quantity)
  return [
    ['예상 청산가', threshold.gt(0) ? display(threshold) : '해당 없음'],
    ['모의 진입 수량', display(quantity, '개')],
    ['모의 거래금액', display(entry)],
  ]
}
