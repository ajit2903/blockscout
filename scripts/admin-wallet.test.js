const assert = require('node:assert/strict')
const test = require('node:test')

const {
  buildTransactions,
  sendTransactions
} = require('../admin/wallet-transfer')

const RECIPIENT = '0x9B7625Eb97AC328BAAcBbabCBCB14bcc7f06479C'
const ACCOUNT = '0x0000000000000000000000000000000000000001'
const THIRTY_TWO_ETH = 32n * 10n ** 18n

test('builds exact ETH chunks without floating-point rounding', () => {
  const transactions = buildTransactions({
    toAddress: RECIPIENT,
    amountEth: '64',
    partSizeEth: '32'
  })

  assert.equal(transactions.length, 2)
  assert.deepEqual(
    transactions.map(transaction => BigInt(transaction.value)),
    [THIRTY_TWO_ETH, THIRTY_TWO_ETH]
  )
  assert.ok(transactions.every(transaction => transaction.to === RECIPIENT))
})

test('rejects invalid addresses, zero amounts, and excess decimal precision', () => {
  assert.throws(
    () => buildTransactions({
      toAddress: 'not-an-address',
      amountEth: '1'
    }),
    /Recipient address must be a valid Ethereum address/
  )
  assert.throws(
    () => buildTransactions({
      toAddress: RECIPIENT,
      amountEth: '0'
    }),
    /Amount must be greater than zero/
  )
  assert.throws(
    () => buildTransactions({
      toAddress: RECIPIENT,
      amountEth: '0.0000000000000000001'
    }),
    /Amount must be a positive ETH amount/
  )
})

test('sends each transaction only through the connected wallet', async () => {
  const requests = []
  const provider = {
    async request(request) {
      requests.push(request)

      if (request.method === 'eth_accounts') return [ACCOUNT]
      if (request.method === 'eth_chainId') return '0x1'
      return `0x${requests.length.toString(16).padStart(64, '0')}`
    }
  }
  const transactions = buildTransactions({
    toAddress: RECIPIENT,
    amountEth: '64',
    partSizeEth: '32'
  })

  const hashes = await sendTransactions(
    provider,
    ACCOUNT,
    '1',
    transactions
  )
  const sentRequests = requests.filter(
    request => request.method === 'eth_sendTransaction'
  )

  assert.equal(hashes.length, 2)
  assert.equal(sentRequests.length, 2)
  assert.deepEqual(sentRequests[0].params[0], {
    from: ACCOUNT,
    to: RECIPIENT,
    value: `0x${THIRTY_TWO_ETH.toString(16)}`
  })
})

test('does not send if the connected wallet is on a different chain', async () => {
  const methods = []
  const provider = {
    async request({ method }) {
      methods.push(method)
      if (method === 'eth_accounts') return [ACCOUNT]
      if (method === 'eth_chainId') return '0x5'
      throw new Error('Unexpected send')
    }
  }

  await assert.rejects(
    sendTransactions(
      provider,
      ACCOUNT,
      '1',
      [{ to: RECIPIENT, value: '1000000000000000000' }]
    ),
    /Wallet is on chain 5; switch to chain 1 and retry/
  )
  assert.equal(methods.includes('eth_sendTransaction'), false)
})

test('reports hashes already returned if a later wallet request fails', async () => {
  let sendCount = 0
  const provider = {
    async request({ method }) {
      if (method === 'eth_accounts') return [ACCOUNT]
      if (method === 'eth_chainId') return '0x1'
      sendCount += 1
      if (sendCount === 1) return '0x' + '1'.repeat(64)
      throw new Error('User rejected the request')
    }
  }

  await assert.rejects(
    sendTransactions(provider, ACCOUNT, '1', [
      { to: RECIPIENT, value: '1000000000000000000' },
      { to: RECIPIENT, value: '1000000000000000000' }
    ]),
    error => {
      assert.match(error.message, /1 earlier transaction\(s\) returned hashes/)
      assert.deepEqual(error.submittedHashes, ['0x' + '1'.repeat(64)])
      return true
    }
  )
})
