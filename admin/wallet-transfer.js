'use strict';

function isAddress(value) {
  return /^0x[a-fA-F0-9]{40}$/.test(String(value).trim());
}

function parseEther(value, fieldName) {
  const match = /^(\d+)(?:\.(\d{1,18}))?$/.exec(String(value).trim());
  if (!match) {
    throw new Error(`${fieldName} must be a positive ETH amount with up to 18 decimal places`);
  }

  const fractionalWei = BigInt((match[2] || '').padEnd(18, '0') || '0');
  return BigInt(match[1]) * 10n ** 18n + fractionalWei;
}

function buildTransactions({ toAddress, amountEth, partSizeEth }) {
  if (!isAddress(toAddress)) {
    throw new Error('Recipient address must be a valid Ethereum address');
  }

  const totalWei = parseEther(amountEth, 'Amount');
  if (totalWei <= 0n) {
    throw new Error('Amount must be greater than zero');
  }

  const hasPartSize = String(partSizeEth ?? '').trim() !== '';
  const partSizeWei = hasPartSize
    ? parseEther(partSizeEth, 'Part size')
    : totalWei;

  if (partSizeWei <= 0n) {
    throw new Error('Part size must be greater than zero');
  }

  const transactions = [];
  let remainingWei = totalWei;

  while (remainingWei > 0n) {
    const valueWei = remainingWei < partSizeWei ? remainingWei : partSizeWei;
    transactions.push({ to: toAddress.trim(), value: valueWei.toString() });
    remainingWei -= valueWei;
  }

  return transactions;
}

async function sendTransactions(provider, account, expectedChainId, transactions, onSubmitted) {
  if (!provider || typeof provider.request !== 'function') {
    throw new Error('A compatible browser wallet is required for live transfers');
  }

  if (!isAddress(account)) {
    throw new Error('Connect a valid wallet account before sending');
  }

  if (!Array.isArray(transactions) || transactions.length === 0) {
    throw new Error('No transactions are prepared');
  }

  const expectedChain = BigInt(String(expectedChainId));
  if (expectedChain <= 0n) {
    throw new Error('Chain ID must be a positive integer');
  }

  const prepared = transactions.map(transaction => {
    if (!isAddress(transaction.to)) {
      throw new Error('Prepared transaction has an invalid recipient');
    }

    const valueWei = BigInt(transaction.value);
    if (valueWei <= 0n) {
      throw new Error('Prepared transaction amount must be greater than zero');
    }

    return {
      from: account,
      to: transaction.to,
      value: `0x${valueWei.toString(16)}`
    };
  });

  const accounts = await provider.request({ method: 'eth_accounts' });
  if (
    !Array.isArray(accounts) ||
    !accounts.some(value => value.toLowerCase() === account.toLowerCase())
  ) {
    throw new Error('Wallet account changed. Connect the intended account and retry');
  }

  const chainId = await provider.request({ method: 'eth_chainId' });
  if (BigInt(chainId) !== expectedChain) {
    throw new Error(`Wallet is on chain ${BigInt(chainId)}; switch to chain ${expectedChain} and retry`);
  }

  const hashes = [];

  for (let index = 0; index < prepared.length; index += 1) {
    let hash;

    try {
      hash = await provider.request({
        method: 'eth_sendTransaction',
        params: [prepared[index]]
      });
    } catch (error) {
      if (hashes.length > 0) {
        const partialError = new Error(
          `Stopped during transaction ${index + 1} of ${prepared.length}; ` +
          `${hashes.length} earlier transaction(s) returned hashes. ` +
          `Check wallet activity before retrying. ${error.message}`
        );
        partialError.submittedHashes = hashes;
        throw partialError;
      }

      throw error;
    }

    hashes.push(hash);
    if (onSubmitted) onSubmitted(hash, index + 1, prepared.length);
  }

  return hashes;
}

const walletTransfer = { buildTransactions, isAddress, sendTransactions };

if (typeof module === 'object' && module.exports) {
  module.exports = walletTransfer;
} else {
  globalThis.AdminWalletTransfer = walletTransfer;
}
