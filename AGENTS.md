# Working in this repository

- Before you change code, read [the standards](docs/standards/README.md) that apply. Always read [Guarantees](docs/standards/guarantees.md) before you touch recording, saving, uploading, deleting or signing in.
- To build and test a part, read its README: [iPhone](ios/README.md), [Rune and Android](rune-app/README.md) or [sign-in](sign-in/README.md).
- The code and its tests say what the app does. If a text disagrees with them, correct the text.
- Run `./scripts/check.sh` before you commit. Until then, say what hasn't been checked.
- `docs/` holds only the standards. Put a fact next to the code it's about, and give research and plans in the chat or the pull request.

## While the user is trying something out

Speed comes first. The loop is edit, build, [install on their phone](ios/README.md#install-on-a-phone), and hear what they think. Aim for a few minutes from request to phone.

- **Make the smallest change that does what they asked,** in the app itself. Save mockups for new screens.
- **Build for the phone and the simulator at the same time.** Use the simulator for one look at what you changed, with the gesture a thumb would use. How it feels is for the user to judge.
- **Hand it over with its gaps.** Say in a sentence what you haven't checked. If you notice something else, name it in a sentence too, and let the user decide whether it's worth the time.
- **Test once, when they're happy,** before you commit. After a small edit, run only the tests it can break. Split UI tests over three simulators.
- **Recording, saving, uploading and deleting are the exception.** Their phone holds real runs, so run those tests before you install.
