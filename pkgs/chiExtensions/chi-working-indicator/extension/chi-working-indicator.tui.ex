defmodule Chi.Ext.ChiWorkingIndicator.TUI do
  @moduledoc "Pi's shimmering working indicator: a spinner and a verb in the color of the thinking level."

  use Chi.TUI.Extension, api: "1.0"

  @spinner ~w(⠋ ⠙ ⠹ ⠸ ⠼ ⠴ ⠦ ⠧ ⠇ ⠏)
  @interval_ms 90
  @colors %{
    off: :thinking_off,
    minimal: :thinking_minimal,
    low: :thinking_low,
    medium: :thinking_medium,
    high: :thinking_high,
    xhigh: :thinking_xhigh,
    max: :thinking_max
  }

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

  @impl Chi.TUI.Extension
  def init(_ctx), do: {:ok, word(), [look(&working/2), on(:agent_start, &next_word/3)]}

  @doc false
  def next_word(_event, _ctx, _word), do: {:noreply, word()}

  defp word, do: Enum.random(@verbs) <> "..."

  @doc false
  def working(%{state: word, theme: theme, session: session}, _width) do
    # What the theme puts around a text: a color, and "faint" for some.
    [open, close] = theme |> Theme.fg(@colors[session.thinking_level], "|") |> String.split("|")
    # The frames have the word already.
    [frames: frames(word, open, close), interval_ms: @interval_ms, text: ""]
  end

  @doc false
  def frames(word, open, close) do
    spinner = List.to_tuple(@spinner)
    count = tuple_size(spinner)
    tones = tones(open)
    letters = String.graphemes(word)
    phases = if tuple_size(tones) == 1, do: 1, else: length(letters)

    for frame <- 0..(div(count * phases, Integer.gcd(count, phases)) - 1) do
      sign = open <> elem(spinner, rem(frame, count)) <> close
      IO.iodata_to_binary([sign, " " | shimmer(letters, rem(frame, phases), tones, close)])
    end
  end

  defp shimmer(letters, phase, tones, close) do
    last = tuple_size(tones) - 1

    for {letter, column} <- Enum.with_index(letters),
        do: [elem(tones, max(0, last - abs(column - phase))), letter, close]
  end

  # The color and three lighter ones; only the color when it is one of the terminal's own.
  defp tones(open) do
    case Regex.run(~r/\A\e\[38;2;(\d+);(\d+);(\d+)m(.*)\z/, open) do
      [_all, r, g, b, faint] ->
        channels = Enum.map([r, g, b], &String.to_integer/1)

        lighter =
          for amount <- [0.12, 0.24, 0.36] do
            rgb =
              Enum.map_join(channels, ";", &Integer.to_string(round(&1 + (255 - &1) * amount)))

            "\e[38;2;#{rgb}m" <> faint
          end

        List.to_tuple([open | lighter])

      nil ->
        {open}
    end
  end
end
