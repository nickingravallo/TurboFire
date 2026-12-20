# TurboFire (hand-written README)

TurboFire is a game theory optimal (GTO) poker solver which allows for studying optimal strategy for real hands played in game. It supports macOS and iOS for desktop and on-the-go studying. Exporting of current nodes is supported to paste straight into your LLM of choice for hand analysis and an explanation of the solver's output. 

[Download the latest release](https://github.com/nickingravallo/TurboFire/releases/latest).

<p align="center">
  <img src="content/screenshot.png" alt="TurboFire screenshot" width="359">
</p>

Once you've visited a node in game that you would like to study, exporting the spot allows you to copy the history of the hand and the current spot to paste into your LLM of choice for analysis of the spot. The example prompt from the hand in the screenshot is available [here](content/llm-prompt.txt).

<p align="center">
  <img src="content/llm.png" alt="LLM hand analysis" width="359">
</p>

## Installation

- **iOS** - Download the unsigned IPA and sideload it within Xcode. There are third party alternatives, but they're not officially supported by Apple.
- **macOS** - Download the app ZIP, unzip it, and drag TurboFire to Applications.

## Requirements

We recommend at least 16 GB of RAM for Macs and 12 GB for iOS devices. Devices with less RAM can run TurboFire with smaller ranges. We’ve tested it on an iPhone 14 Pro with 6 GB of RAM.

## FAQ

### Why doesn’t TurboFire use the GPU?

In preliminary tests, splitting the game tree across a pool of CPU threads was faster than using the GPU alone or combining the CPU and GPU. We may revisit GPU support in the future.

### Why does my solve pause when I switch apps on iOS?

TurboFire can keep solving briefly after you switch apps. On supported devices, you can follow progress in the Dynamic Island. When iOS ends the app’s background processing time, TurboFire pauses the solve and resumes it when you return.

## References

[Blog post explaining how TurboFire works and training a transformer model on its output](https://nickingravallo.github.io/TurboFire/index.html).

[Regret Minimization in Games with Incomplete Information (2007)](https://papers.nips.cc/paper_files/paper/2007/hash/08d98638c6fcd194a4b1e6992063e944-Abstract.html)

[Discounted Regret Minimization (2019)](https://arxiv.org/pdf/1809.04040#:~:text=Counterfactual%20regret%20minimization%20(CFR)%20is,sampling%20in%20the%20game%20tree.)

[OMPEval - Fast C++ Poker Hand Evaluator](https://github.com/zekyll/OMPEval)

<p align="center">
  <a href="https://nickingravallo.github.io/TurboFire/solver.html">
    <img src="ios/App/Assets.xcassets/SolverLogo.imageset/TurboFire.png" alt="TurboFire logo" width="180">
  </a>
</p>
