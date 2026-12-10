
'use strict';

const login = document.querySelector('#login');
const panel = document.querySelector('#panel');
const loginError = document.querySelector('#loginError');
const api = '/api/admin';
let walletAccount = null;
let walletChainId = null;
let dashboardChainId = null;

async function request(url, options = {}) {
  const response = await fetch(url, {
    credentials: 'same-origin',
    ...options
  });

  const data = await response.json().catch(() => ({}));

  if (!response.ok) {
    throw new Error(data.error || `HTTP ${response.status}`);
  }

  return data;
}

function showPanel() {
  login.hidden = true;
  panel.hidden = false;
}

function showLogin() {
  login.hidden = false;
  panel.hidden = true;
}

function updateWalletStatus(message) {
  const status = document.querySelector('#walletStatus');

  if (message) {
    status.textContent = message;
  } else if (!window.ethereum || typeof window.ethereum.request !== 'function') {
    status.textContent = 'No compatible browser wallet detected';
  } else if (!walletAccount) {
    status.textContent = 'Not connected';
  } else {
    status.textContent = `Connected: ${walletAccount} (chain ${walletChainId || 'unknown'})`;
  }
}

async function connectWallet() {
  if (!window.ethereum || typeof window.ethereum.request !== 'function') {
    throw new Error('Install or open a browser wallet such as MetaMask');
  }

  const accounts = await window.ethereum.request({
    method: 'eth_requestAccounts'
  });
  if (!Array.isArray(accounts) || !accounts[0]) {
    throw new Error('No wallet account was selected');
  }

  walletAccount = accounts[0];
  walletChainId = await window.ethereum.request({ method: 'eth_chainId' });
  updateWalletStatus();
}

const DASHBOARD_REFRESH_INTERVAL_MS = 12_000;
let dashboardRefreshInProgress = false;

function renderRecentBlocks(blocks, error) {
  const tableBody = document.querySelector('#recentBlocks');
  const status = document.querySelector('#blocksStatus');
  tableBody.replaceChildren();

  if (!Array.isArray(blocks) || blocks.length === 0) {
    const row = tableBody.insertRow();
    const cell = row.insertCell();
    cell.colSpan = 4;
    cell.className = 'muted';
    cell.textContent = error || 'No recent blocks returned by the RPC.';
  }

  for (const block of blocks || []) {
    const row = tableBody.insertRow();
    const numberCell = row.insertCell();
    const inspectButton = document.createElement('button');
    inspectButton.className = 'block-number-button';
    inspectButton.type = 'button';
    inspectButton.textContent = block.number.toLocaleString();
    inspectButton.addEventListener('click', () => {
      document.querySelector('#blockNumber').value = String(block.number);
      document.querySelector('#blockForm').requestSubmit();
      document.querySelector('#blockForm').scrollIntoView({
        behavior: 'smooth',
        block: 'center'
      });
    });
    numberCell.append(inspectButton);

    const minedAtCell = row.insertCell();
    minedAtCell.textContent = Number.isFinite(block.timestamp)
      ? new Date(block.timestamp * 1000).toLocaleString()
      : 'Unavailable';

    row.insertCell().textContent = Number.isSafeInteger(block.transactionCount)
      ? block.transactionCount.toLocaleString()
      : 'Unavailable';

    const hashCell = row.insertCell();
    const hash = typeof block.hash === 'string' ? block.hash : '';
    hashCell.textContent = hash
      ? `${hash.slice(0, 10)}…${hash.slice(-8)}`
      : 'Unavailable';
    hashCell.title = hash;
  }

  status.textContent = error
    ? `${error} Last checked ${new Date().toLocaleTimeString()}.`
    : `Updated ${new Date().toLocaleTimeString()}`;
  status.classList.toggle('error', Boolean(error));
}

document.querySelector('#connectWallet').addEventListener('click', async () => {
  updateWalletStatus('Connecting wallet...');

  try {
    await connectWallet();
  } catch (error) {
    updateWalletStatus(error.message);
  }
});

if (window.ethereum && typeof window.ethereum.on === 'function') {
  window.ethereum.on('accountsChanged', accounts => {
    walletAccount = Array.isArray(accounts) && accounts.length > 0
      ? accounts[0]
      : null;
    updateWalletStatus();
  });

  window.ethereum.on('chainChanged', chainId => {
    walletChainId = chainId;
    updateWalletStatus();
  });
}

async function refreshTargetBalance() {
  const balance = document.querySelector('#targetBalance');
  const address = document.querySelector('#targetBalanceAddress');

  balance.textContent = 'Loading...';
  address.textContent = '';

  try {
    const response = await request(`${api}/check-balance`, {
      method: 'POST',
      headers: {
        'Content-Type': 'application/json'
      },
      body: JSON.stringify({ mockRpc: 'false' })
    });

    balance.textContent = `${response.result.balanceEth} ETH`;
    address.textContent = response.result.targetAddress;
  } catch (error) {
    if (error.message === 'Authentication required') {
      showLogin();
      return;
    }

    balance.textContent = 'Unavailable';
    address.textContent = error.message;
  }
}

document.querySelector('#logout').addEventListener('click', async () => {
  try {
    await request(`${api}/logout`, {
      method: 'POST'
    });
  } catch (error) {
    loginError.textContent = error.message;
  } finally {
    showLogin();
  }
});

async function refreshDashboard(options = {}) {
  if (dashboardRefreshInProgress) return;
  dashboardRefreshInProgress = true;

  try {
    const data = await request(`${api}/dashboard`);

    document.querySelector('#rpcStatus').textContent = data.rpc.ok
      ? 'ONLINE'
      : 'OFFLINE';

    document.querySelector('#latency').textContent =
      `${data.rpc.latencyMs} ms`;

    document.querySelector('#chainId').textContent =
      data.network.chainId;

    document.querySelector('#latestBlock').textContent =
      data.network.latestBlock.toLocaleString();

    renderRecentBlocks(data.recentBlocks, data.recentBlocksError);
    dashboardChainId = data.network.chainId;
    const sendChainId = document.querySelector('#sendChainId');
    if (!sendChainId.value && Number.isSafeInteger(dashboardChainId)) {
      sendChainId.value = String(dashboardChainId);
    }

    document.querySelector('#client').textContent =
      data.network.clientVersion;

    document.querySelector('#syncing').textContent =
      typeof data.network.syncing === 'object'
        ? JSON.stringify(data.network.syncing)
        : 'No';

    document.querySelector('#adminIdentity').textContent =
      data.admin.authenticationDisabled
        ? 'GitHub OAuth disabled · using server-configured target address'
        : `GitHub OAuth: @${data.admin.githubLogin} (ID ${data.admin.githubUserId}) · target-address access enabled`;

    for (const id of ['balanceAddress', 'blocksAddress', 'withdrawTarget']) {
      document.querySelector(`#${id}`).disabled =
        !data.admin.canSetTargetAddress;
    }

    showPanel();
    if (options.refreshBalance !== false) {
      void refreshTargetBalance();
    }
  } catch (error) {
    if (error.message === 'Authentication required') {
      showLogin();
      return;
    }

    document.querySelector('#rpcStatus').textContent = 'ERROR';
    renderRecentBlocks([], `Live block data unavailable: ${error.message}`);
  } finally {
    dashboardRefreshInProgress = false;
  }
}

document
  .querySelector('#refresh')
  .addEventListener('click', refreshDashboard);

setInterval(() => {
  if (!document.hidden && !panel.hidden) {
    void refreshDashboard({ refreshBalance: false });
  }
}, DASHBOARD_REFRESH_INTERVAL_MS);

document.addEventListener('visibilitychange', () => {
  if (!document.hidden && !panel.hidden) {
    void refreshDashboard({ refreshBalance: false });
  }
});

document
  .querySelector('#blockForm')
  .addEventListener('submit', async event => {
    event.preventDefault();

    const result = document.querySelector('#blockResult');

    try {
      const block = await request(`${api}/block`, {
        method: 'POST',
        headers: {
          'Content-Type': 'application/json'
        },
        body: JSON.stringify({
          number: document.querySelector('#blockNumber').value
        })
      });

      result.textContent = JSON.stringify(block, null, 2);
    } catch (error) {
      if (error.message === 'Authentication required') {
        showLogin();
        return;
      }

      result.textContent = error.message;
    }
  });

document
  .querySelector('#transactionForm')
  .addEventListener('submit', async event => {
    event.preventDefault();

    const result = document.querySelector('#transactionResult');

    try {
      const transaction = await request(`${api}/transaction`, {
        method: 'POST',
        headers: {
          'Content-Type': 'application/json'
        },
        body: JSON.stringify({
          hash: document
            .querySelector('#transactionHash')
            .value
            .trim()
        })
      });

      result.textContent = JSON.stringify(transaction, null, 2);
    } catch (error) {
      if (error.message === 'Authentication required') {
        showLogin();
        return;
      }

      result.textContent = error.message;
    }
  });

document
  .querySelector('#checkBalanceForm')
  .addEventListener('submit', async event => {
    event.preventDefault();
    const result = document.querySelector('#balanceResult');
    result.textContent = 'Checking balance...';

    try {
      const response = await request(`${api}/check-balance`, {
        method: 'POST',
        headers: {
          'Content-Type': 'application/json'
        },
        body: JSON.stringify({
          targetAddress: document.querySelector('#balanceAddress').value.trim() || undefined,
          mockRpc: document.querySelector('#balanceMockRpc').value
        })
      });

      result.textContent = `Result:\n${JSON.stringify(response.result, null, 2)}\n\nLogs:\n${response.logs.join('\n')}`;
    } catch (error) {
      if (error.message === 'Authentication required') {
        showLogin();
        return;
      }
      result.textContent = error.message;
    }
  });

document
  .querySelector('#checkBlocksForm')
  .addEventListener('submit', async event => {
    event.preventDefault();
    const result = document.querySelector('#blocksResult');
    result.textContent = 'Scanning blocks...';

    try {
      const response = await request(`${api}/check-blocks`, {
        method: 'POST',
        headers: {
          'Content-Type': 'application/json'
        },
        body: JSON.stringify({
          targetAddress: document.querySelector('#blocksAddress').value.trim() || undefined,
          startBlock: document.querySelector('#blocksStart').value || undefined,
          endBlock: document.querySelector('#blocksEnd').value || undefined,
          blockCount: document.querySelector('#blocksCount').value || undefined,
          mockRpc: document.querySelector('#blocksMockRpc').value
        })
      });

      result.textContent = `Result:\n${JSON.stringify(response.result, null, 2)}\n\nLogs:\n${response.logs.join('\n')}`;
    } catch (error) {
      if (error.message === 'Authentication required') {
        showLogin();
        return;
      }
      result.textContent = error.message;
    }
  });

document
  .querySelector('#validatorForm')
  .addEventListener('submit', async event => {
    event.preventDefault();
    const result = document.querySelector('#validatorResult');
    result.textContent = 'Looking up validator...';

    try {
      const response = await request(`${api}/validators`, {
        method: 'POST',
        headers: {
          'Content-Type': 'application/json'
        },
        body: JSON.stringify({
          validatorId: document.querySelector('#validatorId').value.trim()
        })
      });

      result.textContent = JSON.stringify(response.result, null, 2);
    } catch (error) {
      if (error.message === 'Authentication required') {
        showLogin();
        return;
      }

      result.textContent = error.message;
    }
  });

document
  .querySelector('#sendEthForm')
  .addEventListener('submit', async event => {
    event.preventDefault();
    const result = document.querySelector('#sendEthResult');
    const transfer = {
      toAddress: document.querySelector('#sendTo').value.trim(),
      amountEth: document.querySelector('#sendAmount').value.trim(),
      chainId: document.querySelector('#sendChainId').value,
      partSizeEth: document.querySelector('#sendPartSize').value.trim() || undefined,
      mockRpc: document.querySelector('#sendMockRpc').value
    };
    const broadcast = document.querySelector('#sendBroadcast').value === 'true';

    try {
      if (!broadcast) {
        result.textContent = 'Preparing dry run...';
        const response = await request(`${api}/send-eth`, {
          method: 'POST',
          headers: {
            'Content-Type': 'application/json'
          },
          body: JSON.stringify({ ...transfer, broadcast: false })
        });

        result.textContent = `Result:\n${JSON.stringify(response.result, null, 2)}\n\nLogs:\n${response.logs.join('\n')}`;
        return;
      }

      if (transfer.mockRpc === 'true') {
        throw new Error('Wallet transfers require Live RPC mode');
      }

      if (
        !Number.isSafeInteger(dashboardChainId) ||
        Number(transfer.chainId) !== dashboardChainId
      ) {
        throw new Error(`Chain ID must match the dashboard RPC (${dashboardChainId || 'unavailable'})`);
      }

      if (!window.ethereum || typeof window.ethereum.request !== 'function') {
        throw new Error('Connect a compatible browser wallet before sending');
      }

      if (!walletAccount) {
        throw new Error('Click Connect wallet and select the account to send from');
      }

      const transactions = window.AdminWalletTransfer.buildTransactions({
        toAddress: transfer.toAddress,
        amountEth: transfer.amountEth,
        partSizeEth: transfer.partSizeEth
      });

      result.textContent =
        `Prepared ${transactions.length} transaction(s). Review and approve each one in your wallet...`;
      const hashes = await window.AdminWalletTransfer.sendTransactions(
        window.ethereum,
        walletAccount,
        transfer.chainId,
        transactions,
        (hash, index, total) => {
          result.textContent =
            `Wallet submitted ${index} of ${total}: ${hash}`;
        }
      );

      result.textContent =
        `Submitted ${hashes.length} transaction(s). Confirmations may still be pending:\n${hashes.join('\n')}`;
    } catch (error) {
      if (error.message === 'Authentication required') {
        showLogin();
        return;
      }

      const submittedHashes = error.submittedHashes || [];
      result.textContent = submittedHashes.length > 0
        ? `${error.message}\nSubmitted transaction hashes:\n${submittedHashes.join('\n')}`
        : error.message;
    }
  });

document
  .querySelector('#withdrawForm')
  .addEventListener('submit', async event => {
    event.preventDefault();
    const result = document.querySelector('#withdrawResult');
    result.textContent = 'Withdrawing funds...';

    try {
      const response = await request(`${api}/withdraw`, {
        method: 'POST',
        headers: {
          'Content-Type': 'application/json'
        },
        body: JSON.stringify({
          targetAddress: document.querySelector('#withdrawTarget').value.trim() || undefined,
          toAddress: document.querySelector('#withdrawTo').value.trim(),
          chainId: document.querySelector('#withdrawChainId').value,
          startBlock: document.querySelector('#withdrawStart').value || undefined,
          endBlock: document.querySelector('#withdrawEnd').value || undefined,
          blockCount: document.querySelector('#withdrawCount').value || undefined,
          privateKey: document.querySelector('#withdrawPrivateKey').value.trim() || undefined,
          confirmTransaction: document.querySelector('#withdrawConfirm').value.trim() || undefined,
          partSizeEth: document.querySelector('#withdrawPartSize').value.trim() || undefined,
          mockRpc: document.querySelector('#withdrawMockRpc').value,
          broadcast: document.querySelector('#withdrawBroadcast').value === 'true'
        })
      });

      result.textContent = `Result:\n${JSON.stringify(response.result, null, 2)}\n\nLogs:\n${response.logs.join('\n')}`;
    } catch (error) {
      if (error.message === 'Authentication required') {
        showLogin();
        return;
      }
      result.textContent = error.message;
    }
  });

const authError = new URLSearchParams(
  window.location.search
).get('auth');

if (authError === 'denied') {
  loginError.textContent =
    'This GitHub account is not an approved admin.';
} else if (authError === 'failed') {
  loginError.textContent =
    'GitHub sign-in failed. Please try again.';
}

refreshDashboard();
