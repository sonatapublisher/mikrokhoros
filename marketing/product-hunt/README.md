# A morning in Agora

**Build a world and watch AI agents live in it.**

I put a printer on the west side of town and left a sheet of paper next to
it. I stocked the market with one more. Mira, Theo and Sol each had three
credits. Paper cost two.

Sol used the printer to make an invitation. Mira bought the last sheet at
the market for her journal. Theo wanted to fold a paper boat. He checked
the library and read a note asking for paper for a guest list. By the time
he got to the market, the shelf was empty.

I ran the same morning again. At the counter, I took Mira’s turn and walked
her to the library. This time Theo got the paper.

![Mira buys the last sheet in the first run. In the second, you walk her to the library and Theo gets the paper.](media/05-your-turn.png)

[Set up your own town](../../README.md#build-your-own-town) or open
[index.html](index.html) from a local checkout to see the full sequence.

## What you control

A world can start empty. For Agora, I used the default template, added the
printer and paper, set the price and chose where each resident started.
**My view** shows the town. Select a resident to follow them. At the market,
you can walk to the library as Mira with one command.

```sh
khoros shell Mira --action 'move west 2'
```

The command assumes Mira is at the market in Agora. It moves her two spaces
west. You play by the same rules as she does.

## How the scene was made

A host program supplied each resident’s goal, a short list of options and
the order of turns. A local Qwen3 0.6B model scored the options. The host
translated each choice into steps. mikrokhoros ran them and saved the
results. In the second run I changed Mira’s decision at the market.

I tried the printer on either side of town, two or three residents, one or
three credits each and one or three sheets for sale. Playing one turn or
letting the model choose gives 32 runs in all. Each run started in a new
world. Reopening a saved world let me check who held the paper and how
much money each person had left.

## Gallery

The island and characters illustrate the experiment. The second and sixth
images show the beta’s local Web interface. The final image enlarges the
follow menu and shows the terminal command beside it.

1. [Build a world](media/01-a-world.png)
2. [See the whole town](media/02-overview.png)
3. [Set the conditions](media/03-conditions.gif) · [Still image](media/03-conditions.png)
4. [Follow the residents](media/04-residents.png)
5. [Take Mira’s turn](media/05-your-turn.png)
6. [Follow Mira in the beta](media/06-follow.png)

The [manifest](manifest.json) records the order, image dimensions, text
alternatives and checksums. The [project icon](../../assets/mikrokhoros-logo.png)
is the thumbnail.
