# AGENTS.md

These are the rules for an agent that does work in this repository.

## 1. Language

Write all the content of this repository in English.
This includes the code, the comments, the file names, and the documentation.
This also includes the commit messages and the text that a script prints.

The chat language is not part of this rule.
Reply to the user in the language of the user.

## 2. Simplified Technical English

Write English that obeys ASD-STE100. These rules apply most frequently:

- Write short sentences. Use a maximum of 20 words in an instruction.
- Use a maximum of 25 words in a descriptive sentence.
- Use the active voice.
- Use the simple present, the simple past, or the simple future.
- Write one instruction in one sentence.
- Use the same word for the same thing each time. Do not use a synonym.
- Write a warning as a command. Put the command first.
- Explain an abbreviation the first time you write it.

## 3. Comments in the code

Keep the number of comments to a minimum.
Do not write a comment that tells the reader what the code does.
Write a comment only when the reason is not visible in the code: an external
system causes a constraint, a better-looking solution does not work, or a value
has a limit that the code does not show.
If you need more than four lines, write a note and point to it.

## 4. Notes

Keep the long context in the `notes/` directory, one Markdown file for each
topic, with the date in the format YYYY-MM-DD. A note holds what the task was,
what did not work and why, and what to examine if the problem occurs again.

## 5. Secrets

Do not put a secret in a file that git tracks: a token, a password, a password
hash, or a private key. Tests generate throwaway keys at build time.
Boot parameters hold secrets. Never commit a rendered parameter file.

## 6. Pins

Pin every input. `flake.lock` pins nixpkgs. `nix/images.nix` pins every
container image by digest, and it is the only place that names an image.
OpenTofu modules commit `.terraform.lock.hcl` and never a state or `.tfvars` file.

## 7. Platforms

Keep the image free of platform code, except under `nix/platforms/`.
Keep each platform deployment in its own module under `terraform/modules/`.

## 8. Commits

Write the commit message in English, in the imperative form.
Tell the reader why you made the change. The diff shows what changed.
Do not add a trailer or a line that attributes the work to an AI.
