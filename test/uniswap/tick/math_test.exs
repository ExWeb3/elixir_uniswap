defmodule Uniswap.Tick.MathTest do
  use ExUnit.Case, async: true
  doctest Uniswap.Tick.Math
  import Bitwise
  alias Uniswap.Tick

  @min_tick -887_272
  @max_tick 887_272
  @min_sqrt_ratio 4_295_128_739
  @max_sqrt_ratio 1_461_446_703_485_210_103_287_273_052_203_988_822_378_723_970_342

  @sample_ticks [
    50,
    100,
    250,
    500,
    1_000,
    2_500,
    3_000,
    4_000,
    5_000,
    50_000,
    150_000,
    250_000,
    500_000,
    738_203
  ]

  # Uniswap v3-core test/__snapshots__/TickMath.spec.ts.snap and
  # test/TickMath.spec.ts (v4-core test/libraries/TickMath.t.sol lists the same
  # boundary values).
  @sqrt_ratio_vectors [
    {@min_tick, @min_sqrt_ratio},
    {@min_tick + 1, 4_295_343_490},
    {-738_203, 7_409_801_140_451},
    {-500_000, 1_101_692_437_043_807_371},
    {-250_000, 295_440_463_448_801_648_376_846},
    {-150_000, 43_836_292_794_701_720_435_367_485},
    {-50_000, 6_504_256_538_020_985_011_912_221_507},
    {-5_000, 61_703_726_247_759_831_737_814_779_831},
    {-4_000, 64_867_181_785_621_769_311_890_333_195},
    {-3_000, 68_192_822_843_687_888_778_582_228_483},
    {-2_500, 69_919_044_979_842_180_277_688_105_136},
    {-1_000, 75_364_347_830_767_020_784_054_125_655},
    {-500, 77_272_108_795_590_369_356_373_805_297},
    {-250, 78_244_023_372_248_365_697_264_290_337},
    {-100, 78_833_030_112_140_176_575_862_854_579},
    {-50, 79_030_349_367_926_598_376_800_521_322},
    {50, 79_426_470_787_362_580_746_886_972_461},
    {100, 79_625_275_426_524_748_796_330_556_128},
    {250, 80_224_679_980_005_306_637_834_519_095},
    {500, 81_233_731_461_783_161_732_293_370_115},
    {1_000, 83_290_069_058_676_223_003_182_343_270},
    {2_500, 89_776_708_723_587_163_891_445_672_585},
    {3_000, 92_049_301_871_182_272_007_977_902_845},
    {4_000, 96_768_528_593_268_422_080_558_758_223},
    {5_000, 101_729_702_841_318_637_793_976_746_270},
    {50_000, 965_075_977_353_221_155_028_623_082_916},
    {150_000, 143_194_173_941_309_278_083_010_301_478_497},
    {250_000, 21_246_587_762_933_397_357_449_903_968_194_344},
    {500_000, 5_697_689_776_495_288_729_098_254_600_827_762_987_878},
    {738_203, 847_134_979_253_254_120_489_401_328_389_043_031_315_994_541},
    {@max_tick - 1, 1_461_373_636_630_004_318_706_518_188_784_493_106_690_254_656_249},
    {@max_tick, @max_sqrt_ratio}
  ]

  # Same sources: getTickAtSqrtRatio results, including the encodePriceSqrt
  # ratios 1e-12, 1e-6, 1/64, 1/8, 1/2, 1, 2, 8, 64, 1e6 and 1e12.
  @tick_vectors [
    {@min_sqrt_ratio, @min_tick},
    {4_295_343_490, @min_tick + 1},
    {79_228_162_514_264_337_593_543, -276_325},
    {79_228_162_514_264_337_593_543_950, -138_163},
    {9_903_520_314_283_042_199_192_993_792, -41_591},
    {28_011_385_487_393_069_959_365_969_113, -20_796},
    {56_022_770_974_786_139_918_731_938_227, -6_932},
    {79_228_162_514_264_337_593_543_950_336, 0},
    {112_045_541_949_572_279_837_463_876_454, 6_931},
    {224_091_083_899_144_559_674_927_752_909, 20_795},
    {633_825_300_114_114_700_748_351_602_688, 41_590},
    {79_228_162_514_264_337_593_543_950_336_000, 138_162},
    {79_228_162_514_264_337_593_543_950_336_000_000, 276_324},
    {1_461_373_636_630_004_318_706_518_188_784_493_106_690_254_656_249, @max_tick - 1},
    {@max_sqrt_ratio - 1, @max_tick - 1}
  ]

  @common_tick_spacings [1, 10, 60, 200]

  describe "sqrt_ratio_at_tick" do
    test "tick is at most diff of 1/100th of a bips" do
      for tick <- @sample_ticks do
        expected_result = sqrt_ratio(tick)

        {:ok, result} = Tick.Math.sqrt_ratio_at_tick(tick)
        abs_diff = abs(result - expected_result)
        assert abs_diff / expected_result < 0.000001
      end
    end

    test "matches the Uniswap Solidity test vectors" do
      for {tick, sqrt_ratio} <- @sqrt_ratio_vectors do
        assert Tick.Math.sqrt_ratio_at_tick(tick) == {:ok, sqrt_ratio}, "tick #{tick}"
      end
    end

    test "returns error with invalid ticks" do
      assert {:ok, _} = Tick.Math.sqrt_ratio_at_tick(@min_tick)
      assert {:ok, _} = Tick.Math.sqrt_ratio_at_tick(@max_tick)

      assert {:error, :invalid_tick} = Tick.Math.sqrt_ratio_at_tick(@min_tick - 1)
      assert {:error, :invalid_tick} = Tick.Math.sqrt_ratio_at_tick(@max_tick + 1)
    end
  end

  describe "tick_at_sqrt_ratio" do
    test "matches the Uniswap Solidity test vectors" do
      for {sqrt_ratio, tick} <- @tick_vectors do
        assert Tick.Math.tick_at_sqrt_ratio(sqrt_ratio) == {:ok, tick}, "sqrt ratio #{sqrt_ratio}"
      end
    end

    test "floors negative fractional ticks" do
      # A raw price of 1e-12 (e.g. DAI (18) / USDC (6) at 1.0) is tick
      # log_1.0001(1e-12) = -276324.03. Uniswap floors it to -276325; truncating
      # toward zero would give -276324.
      sqrt_ratio = div(1 <<< 96, 10 ** 6)
      assert Tick.Math.tick_at_sqrt_ratio(sqrt_ratio) == {:ok, -276_325}

      assert Tick.Math.sqrt_ratio_at_tick!(-276_325) <= sqrt_ratio
      assert sqrt_ratio < Tick.Math.sqrt_ratio_at_tick!(-276_324)

      # Just above a negative tick's price is still that tick.
      assert Tick.Math.tick_at_sqrt_ratio!(Tick.Math.sqrt_ratio_at_tick!(-200_312) + 1) ==
               -200_312
    end

    test "is the inverse of sqrt_ratio_at_tick for a large tick set" do
      for tick <- roundtrip_ticks() do
        sqrt_ratio = Tick.Math.sqrt_ratio_at_tick!(tick)
        next_sqrt_ratio = Tick.Math.sqrt_ratio_at_tick!(tick + 1)

        assert Tick.Math.tick_at_sqrt_ratio(sqrt_ratio) == {:ok, tick}, "tick #{tick}"

        assert Tick.Math.tick_at_sqrt_ratio(next_sqrt_ratio - 1) == {:ok, tick},
               "largest price in tick #{tick}"

        assert Tick.Math.tick_at_sqrt_ratio(div(sqrt_ratio + next_sqrt_ratio, 2)) == {:ok, tick},
               "middle price in tick #{tick}"

        if tick + 1 < @max_tick do
          assert Tick.Math.tick_at_sqrt_ratio(next_sqrt_ratio) == {:ok, tick + 1},
                 "lowest price in tick #{tick + 1}"
        end
      end
    end

    test "returns the greatest tick whose sqrt ratio is at most the input" do
      :rand.seed(:exsss, {20_260, 1_216, 887_272})

      for _ <- 1..5_000 do
        sqrt_ratio = random_sqrt_ratio()
        {:ok, tick} = Tick.Math.tick_at_sqrt_ratio(sqrt_ratio)

        assert Tick.Math.sqrt_ratio_at_tick!(tick) <= sqrt_ratio, "sqrt ratio #{sqrt_ratio}"
        assert sqrt_ratio < Tick.Math.sqrt_ratio_at_tick!(tick + 1), "sqrt ratio #{sqrt_ratio}"
      end
    end

    test "returns error with invalid sqrt ratio" do
      assert {:ok, @min_tick} = Tick.Math.tick_at_sqrt_ratio(@min_sqrt_ratio)
      assert {:ok, _} = Tick.Math.tick_at_sqrt_ratio(@max_sqrt_ratio - 1)

      # The max is exclusive: a pool price never reaches the price at the max tick.
      for invalid <- [@min_sqrt_ratio - 1, @max_sqrt_ratio, @max_sqrt_ratio + 1, 0, -1, 1.0e20] do
        assert {:error, :invalid_sqrt_ratio} = Tick.Math.tick_at_sqrt_ratio(invalid)
      end

      assert_raise ArgumentError, fn -> Tick.Math.tick_at_sqrt_ratio!(@max_sqrt_ratio) end
      assert_raise ArgumentError, fn -> Tick.Math.tick_at_sqrt_ratio!(@min_sqrt_ratio - 1) end
    end
  end

  # Every tick in -5000..5000, ~4500 ticks spread over the full range, the range
  # ends, and every multiple of the common tick spacings with its usable bounds.
  defp roundtrip_ticks do
    dense = Enum.to_list(-5_000..5_000)
    spread = Enum.take_every(@min_tick..(@max_tick - 1), 397)
    edges = [@min_tick, @min_tick + 1, @max_tick - 2, @max_tick - 1, -1, 0, 1]

    spacing_multiples =
      Enum.flat_map(@common_tick_spacings -- [1], fn spacing ->
        Enum.to_list(min_usable_tick(spacing)..max_usable_tick(spacing)//spacing)
      end)

    usable_bounds =
      Enum.flat_map(@common_tick_spacings, fn spacing ->
        [min_usable_tick(spacing), max_usable_tick(spacing)]
      end)

    # MAX_TICK itself has no tick above it, and its sqrt ratio is out of domain.
    (dense ++ spread ++ edges ++ spacing_multiples ++ usable_bounds)
    |> Enum.filter(&(&1 < @max_tick))
    |> Enum.uniq()
  end

  # TickMath.minUsableTick / maxUsableTick (Solidity `/` truncates toward zero)
  defp min_usable_tick(spacing), do: div(@min_tick, spacing) * spacing
  defp max_usable_tick(spacing), do: div(@max_tick, spacing) * spacing

  # Log-uniform over the valid domain: a random bit length, then a random value
  # of that length, kept inside [MIN_SQRT_RATIO, MAX_SQRT_RATIO).
  defp random_sqrt_ratio do
    bits = 32 + :rand.uniform(128)
    value = (1 <<< (bits - 1)) + :rand.uniform(1 <<< (bits - 1)) - 1
    value |> max(@min_sqrt_ratio) |> min(@max_sqrt_ratio - 1)
  end

  defp sqrt_ratio(tick) do
    pow(Decimal.from_float(Tick.Math.tick_base()), tick)
    |> Decimal.sqrt()
    |> Decimal.mult(1 <<< 96)
    |> round_to_integer()
    |> Decimal.to_integer()
  end

  # Decimal 3 keeps 34 significant digits, so the reference value can carry a
  # fraction that `Decimal.to_integer/1` refuses to drop. Values wider than the
  # precision are already integral, and `Decimal.round/2` would reject them.
  defp round_to_integer(decimal) do
    if Decimal.integer?(decimal), do: decimal, else: Decimal.round(decimal, 0)
  end

  defp(pow(n, p, acc \\ Decimal.new(1)))

  defp pow(n, p, acc) when p < 0 do
    Decimal.new(1) |> Decimal.div(pow(n, -p, acc))
  end

  defp pow(_n, 0, acc) do
    acc
  end

  defp pow(n, p, acc) do
    pow(n, p - 1, Decimal.mult(acc, n))
  end
end
