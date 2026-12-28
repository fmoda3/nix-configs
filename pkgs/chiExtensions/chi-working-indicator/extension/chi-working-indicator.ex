defmodule Chi.Ext.ChiWorkingIndicator do
  @moduledoc "Pi's shimmering working indicator, ported to Chi's native spinner."
  @behaviour Chi.Extension

  alias Chi.Extension.{API, Context, Event, UI}
  alias Chi.TUI.Core.Theme

  @spinner ~w(⠋ ⠙ ⠹ ⠸ ⠼ ⠴ ⠦ ⠧ ⠇ ⠏)
  @interval_ms 90

  # Same verb bank as pi-working-indicator's verbs.ts.
  @verbs ~w(
    Accomplishing Actioning Actualizing Architecting Baking Beaming Beboppin' Befuddling
    Billowing Blanching Bloviating Boogieing Boondoggling Booping Bootstrapping Brewing Bunning
    Burrowing Calculating Caramelizing Cascading Catapulting Cerebrating Channeling
    Choreographing Churning Clauding Coalescing Cogitating Combobulating Composing Computing
    Concocting Considering Contemplating Cooking Crafting Creating Crunching Crystallizing
    Cultivating Deciphering Deliberating Determining Dilly-dallying Discombobulating Doing
    Doodling Drizzling Ebbing Effecting Elucidating Embellishing Enchanting Envisioning
    Fermenting Fiddle-faddling Finagling Flambéing Flibbertigibbeting Flowing Flummoxing
    Fluttering Forging Forming Frolicking Frosting Gallivanting Galloping Garnishing Generating
    Gesticulating Germinating Gitifying Grooving Gusting Harmonizing Hashing Hatching Herding
    Honking Hullaballooing Hyperspacing Ideating Imagining Improvising Incubating Inferring
    Infusing Ionizing Jitterbugging Julienning Kerfuffling Kneading Leavening Levitating
    Lollygagging Manifesting Marinating Meandering Metamorphosing Misting Moonwalking Moseying
    Mulling Mustering Nebulizing Nesting Newspapering Noodling Nucleating Onioning Orbiting
    Orchestrating Osmosing Perambulating Percolating Perusing Philosophizing Photosynthesizing
    Polishing Pollinating Pondering Pontificating Pouncing Precipitating Prestidigitating
    Processing Proofing Propagating Puttering Puzzling Quantumizing Razzle-dazzling
    Razzmatazzing Recombobulating Reticulating Roosting Ruminating Sautéing Scampering
    Schlepping Scurrying Seasoning Shenaniganing Shimmying Simmering Skedaddling Sketching
    Slithering Smooshing Sock-hopping Spelunking Spinning Sprouting Stewing Sublimating Swirling
    Swooping Symbioting Synthesizing Tempering Thinking Thundering Tinkering Tomfoolering
    Topsy-turvying Transfiguring Transmogrifying Transmuting Twisting Undulating Unfurling
    Unraveling Vibing Waddling Wandering Warping Whatchamacalliting Whirlpooling Whirring
    Whisking Wibbling Working Wrangling Zesting Zigzagging
  )

  @impl Chi.Extension
  def init(api) do
    API.on(api, :session_start, &pick_word/3)
    API.on(api, :agent_start, &pick_word/3)
    API.on(api, :thinking_level_select, &recolor/3)
    {:ok, nil}
  end

  defp pick_word(_, %{mode: :interactive, has_ui: true} = ctx, _state) do
    word = Enum.random(@verbs) <> "..."
    apply_indicator(ctx, word, Context.thinking_level(ctx))
    {:noreply, word}
  end

  defp pick_word(_, _ctx, state), do: {:noreply, state}

  defp recolor(
         %Event.ThinkingLevelSelect{level: level},
         %{mode: :interactive, has_ui: true} = ctx,
         word
       )
       when is_binary(word) do
    apply_indicator(ctx, word, level)
    {:noreply, word}
  end

  defp recolor(_event, _ctx, state), do: {:noreply, state}

  defp apply_indicator(ctx, word, level) do
    base = Theme.fg_ansi(UI.theme(ctx), Theme.thinking_token(level))
    UI.set_working_indicator(ctx, indicator(word, base))
    # The custom frame already includes the message.
    UI.set_working_message(ctx, "\u200B")
  end

  @doc false
  def indicator(word, base) do
    spinner = List.to_tuple(@spinner)
    count = tuple_size(spinner)
    tones = tones(base)
    letters = String.graphemes(word)
    positions = max(1, Enum.count(letters, &(String.trim(&1) != "")))
    phases = if tuple_size(tones) == 1, do: 1, else: positions
    frame_count = div(count * phases, Integer.gcd(count, phases))

    frames =
      for frame <- 0..(frame_count - 1) do
        paint(elem(spinner, rem(frame, count)), base) <>
          " " <> shimmer(letters, rem(frame, phases), tones)
      end

    [frames: frames, interval_ms: @interval_ms]
  end

  defp shimmer(letters, phase, tones) do
    last = tuple_size(tones) - 1

    {parts, _} =
      Enum.map_reduce(letters, 0, fn letter, column ->
        if String.trim(letter) == "" do
          {letter, column}
        else
          tone = elem(tones, max(0, last - abs(column - phase)))
          {paint(letter, tone), column + 1}
        end
      end)

    IO.iodata_to_binary(parts)
  end

  defp tones(base) do
    case Regex.run(~r/\A\e\[38;2;(\d+);(\d+);(\d+)m(.*)\z/, base) do
      [_, r, g, b, suffix] ->
        channels = Enum.map([r, g, b], &String.to_integer/1)

        lighter =
          for amount <- [0.12, 0.24, 0.36] do
            rgb =
              Enum.map_join(channels, ";", &Integer.to_string(round(&1 + (255 - &1) * amount)))

            "\e[38;2;#{rgb}m" <> suffix
          end

        List.to_tuple([base | lighter])

      nil ->
        {base}
    end
  end

  defp paint(text, ""), do: text

  defp paint(text, color) do
    reset = if String.ends_with?(color, "\e[2m"), do: "\e[22;39m", else: "\e[39m"
    color <> text <> reset
  end
end
