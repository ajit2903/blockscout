defmodule EthereumJSONRPC.TransactionTest do
  use ExUnit.Case, async: true

  doctest EthereumJSONRPC.Transaction

  alias EthereumJSONRPC.Transaction

  describe "to_elixir/1" do
    test "skips unsupported keys" do
      map = %{"key" => "value", "key1" => "value1"}

      assert %{ignore: :ignore} = Transaction.to_elixir(map)
    end

    test "converts authorizationList entries to signed authorization params" do
      map = %{
        "authorizationList" => [
          %{
            "chainId" => "0x1",
            "address" => "0x1234567890123456789012345678901234567890",
            "nonce" => "0x0",
            "r" => "0x1",
            "s" => "0x2",
            "v" => "0x0"
          }
        ]
      }

      assert %{
               "authorizationList" => [
                 %{
                   chain_id: 1,
                   address: "0x1234567890123456789012345678901234567890",
                   nonce: 0,
                   r: 1,
                   s: 2,
                   v: 0
                 }
               ]
             } = Transaction.to_elixir(map)
    end

    test "converts an empty authorizationList to an empty list" do
      assert %{"authorizationList" => []} = Transaction.to_elixir(%{"authorizationList" => []})
    end

    test "converts multiple authorizationList entries preserving order" do
      map = %{
        "authorizationList" => [
          %{"chainId" => "0x1", "address" => "0xa", "nonce" => "0x0", "r" => "0x1", "s" => "0x1", "v" => "0x0"},
          %{"chainId" => "0x2", "address" => "0xb", "nonce" => "0x1", "r" => "0x2", "s" => "0x2", "v" => "0x1"}
        ]
      }

      assert %{"authorizationList" => [first, second]} = Transaction.to_elixir(map)
      assert first.chain_id == 1
      assert first.address == "0xa"
      assert second.chain_id == 2
      assert second.address == "0xb"
    end
  end

  describe "elixir_to_params/1" do
    test "includes authorization_list when authorizationList is present" do
      authorization_list = [
        %{chain_id: 1, address: "0xa", nonce: 0, r: 1, s: 2, v: 0}
      ]

      elixir = %{
        "blockHash" => "0x4e3a3754410177e6937ef1f84bba68ea139e8d1a2258c5f85db9f1cd715a1bdd",
        "blockNumber" => 46147,
        "from" => "0xa1e4380a3b1f749673e270229993ee55f35663b4",
        "gas" => 21000,
        "gasPrice" => 50_000_000_000_000,
        "hash" => "0x5c504ed432cb51138bcf09aa5e8a410dd4a1e204ef84bfed1be16dfba1b22060",
        "input" => "0x",
        "nonce" => 0,
        "r" => 1,
        "s" => 2,
        "to" => "0x5df9b87991262f6ba471f09758cde1c0fc1de734",
        "transactionIndex" => 0,
        "type" => 4,
        "v" => 28,
        "value" => 31337,
        "maxPriorityFeePerGas" => 0,
        "maxFeePerGas" => 0,
        "authorizationList" => authorization_list
      }

      assert %{authorization_list: ^authorization_list} = Transaction.elixir_to_params(elixir)
    end

    test "does not add authorization_list key when authorizationList is absent" do
      elixir = %{
        "blockHash" => "0x4e3a3754410177e6937ef1f84bba68ea139e8d1a2258c5f85db9f1cd715a1bdd",
        "blockNumber" => 46147,
        "from" => "0xa1e4380a3b1f749673e270229993ee55f35663b4",
        "gas" => 21000,
        "gasPrice" => 50_000_000_000_000,
        "hash" => "0x5c504ed432cb51138bcf09aa5e8a410dd4a1e204ef84bfed1be16dfba1b22060",
        "input" => "0x",
        "nonce" => 0,
        "r" => 1,
        "s" => 2,
        "to" => "0x5df9b87991262f6ba471f09758cde1c0fc1de734",
        "transactionIndex" => 0,
        "type" => 2,
        "v" => 28,
        "value" => 31337,
        "maxPriorityFeePerGas" => 0,
        "maxFeePerGas" => 0
      }

      refute Map.has_key?(Transaction.elixir_to_params(elixir), :authorization_list)
    end
  end

  describe "elixir_to_params/1" do
    test "adds compatibility defaults to minimal PostExec transactions only on OP Stack chains" do
      transaction = %{
        "blockHash" => "0xab6dfcf5ad132602e939db5f84f56945b1be4e136daab002f9bf9ff0c7f9f7a5",
        "blockNumber" => 27,
        "gas" => 0,
        "hash" => "0x39ee8fea8d4e719a75a5d64a4d5e34bdbd62f2543c88d00d0f00f91c8f1d8a20",
        "input" => "0xc3011b80",
        "transactionIndex" => 17,
        "type" => 0x7D,
        "value" => 0
      }

      if Application.get_env(:explorer, :chain_type) == :optimism do
        assert Transaction.elixir_to_params(transaction) == %{
                 block_hash: "0xab6dfcf5ad132602e939db5f84f56945b1be4e136daab002f9bf9ff0c7f9f7a5",
                 block_number: 27,
                 from_address_hash: "0x0000000000000000000000000000000000000000",
                 gas: 0,
                 gas_price: 0,
                 hash: "0x39ee8fea8d4e719a75a5d64a4d5e34bdbd62f2543c88d00d0f00f91c8f1d8a20",
                 index: 17,
                 input: "0xc3011b80",
                 nonce: 0,
                 r: 0,
                 s: 0,
                 to_address_hash: nil,
                 transaction_index: 17,
                 type: 0x7D,
                 v: 0,
                 value: 0
               }
      else
        assert_raise FunctionClauseError, fn -> Transaction.elixir_to_params(transaction) end
      end
    end

    test "preserves standard fields for type 0x7D transactions" do
      authorization_list = [%{"address" => "0x0000000000000000000000000000000000000001", "nonce" => 1}]

      assert %{
               created_contract_address_hash: "0x0000000000000000000000000000000000000002",
               from_address_hash: "0x0000000000000000000000000000000000000003",
               max_fee_per_gas: 30,
               max_priority_fee_per_gas: 2,
               authorization_list: ^authorization_list,
               type: 0x7D
             } =
               Transaction.elixir_to_params(%{
                 "authorizationList" => authorization_list,
                 "blockHash" => "0xab6dfcf5ad132602e939db5f84f56945b1be4e136daab002f9bf9ff0c7f9f7a5",
                 "blockNumber" => 27,
                 "creates" => "0x0000000000000000000000000000000000000002",
                 "from" => "0x0000000000000000000000000000000000000003",
                 "gas" => 21_000,
                 "gasPrice" => 10,
                 "hash" => "0x39ee8fea8d4e719a75a5d64a4d5e34bdbd62f2543c88d00d0f00f91c8f1d8a20",
                 "input" => "0x",
                 "maxFeePerGas" => 30,
                 "maxPriorityFeePerGas" => 2,
                 "nonce" => 1,
                 "transactionIndex" => 17,
                 "type" => 0x7D,
                 "value" => 1
               })
    end
  end
end
