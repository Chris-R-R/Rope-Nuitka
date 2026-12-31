<img width="2343" height="1375" alt="Screenshot 2026-07-11 132434" src="https://github.com/user-attachments/assets/abb3cfe1-9ec6-4ce5-b8fe-8c9de7a45294" />

This fork of Rope repackages Rope with Nuitka to create a simpler experience, aimed at non-developer windows users who just want to download and use Rope without the hassle of installing Python and other dependencies.
Everything is included in the zip file. The file build-rope-nuitka.ps1 is a script for building the Nuitka version, along with an installer. 

To generate the standalone build you just need the build-rope-nuitka.ps1 file.

To run the script, open a command prompt and type **powershell.exe -ExecutionPolicy Bypass -File build-rope-nuitka.ps1**

The script will download the code from Hillobar's Rope repo, download everything that is needed and build Rope.exe

I will be providing zip files of everything needed to run.

### Known issues 
 - When video is exported via ffmpeg, a console window appears
 - The settings tab is invisible (it is just to the right of "Parameters", and appears when you click there)

At this point I just wanted to make a standalone version of Rope so I haven't made any changes to the actual source code but I might do so in the future to fix the issues mentioned above, and anything else that might annoy me enough.

The text below is Hillobar's original README text.


Rope implements the insightface inswapper_128 model with a helpful GUI.
### [Discord](https://discord.gg/EcdVAFJzqp)

### [Donate](https://www.paypal.com/donate/?hosted_button_id=Y5SB9LSXFGRF2)

### ${{\color{Goldenrod}{\textsf{Last Updated 2026-07-11}}}}$ ###
### ${{\color{Goldenrod}{\textsf{Welcome to Rope-Bronze!}}}}$ ###

### Updates for Rope-Bronze: ###
* New, more responsive UI
* TRT Engine for better performance
* Batched inswapper for better 256 and 512 mode performance
* Settings tab for managing folders, models threading, benchmarking, ...
* New Likeness / Fidelity settings
* Color Matching (LAB) for accureate color matching
* XSeg masker
* Easier Embedding management. Drag and drop embeddings to reorder them.
* New Capture mode. Move and resize a window on your desktop to swap whatever is in it.

### Disclaimer: ###
Rope is a personal project that I'm making available to the community as a thank you for all of the contributors ahead of me.
I've copied the disclaimer from [Swap-Mukham](https://github.com/harisreedhar/Swap-Mukham) here since it is well-written and applies 100% to this repo.
 
I would like to emphasize that our swapping software is intended for responsible and ethical use only. I must stress that users are solely responsible for their actions when using our software.

Intended Usage: This software is designed to assist users in creating realistic and entertaining content, such as movies, visual effects, virtual reality experiences, and other creative applications. I encourage users to explore these possibilities within the boundaries of legality, ethical considerations, and respect for others' privacy.

Ethical Guidelines: Users are expected to adhere to a set of ethical guidelines when using our software. These guidelines include, but are not limited to:

Not creating or sharing content that could harm, defame, or harass individuals. Obtaining proper consent and permissions from individuals featured in the content before using their likeness. Avoiding the use of this technology for deceptive purposes, including misinformation or malicious intent. Respecting and abiding by applicable laws, regulations, and copyright restrictions.

Privacy and Consent: Users are responsible for ensuring that they have the necessary permissions and consents from individuals whose likeness they intend to use in their creations. We strongly discourage the creation of content without explicit consent, particularly if it involves non-consensual or private content. It is essential to respect the privacy and dignity of all individuals involved.

Legal Considerations: Users must understand and comply with all relevant local, regional, and international laws pertaining to this technology. This includes laws related to privacy, defamation, intellectual property rights, and other relevant legislation. Users should consult legal professionals if they have any doubts regarding the legal implications of their creations.

Liability and Responsibility: We, as the creators and providers of the deep fake software, cannot be held responsible for the actions or consequences resulting from the usage of our software. Users assume full liability and responsibility for any misuse, unintended effects, or abusive behavior associated with the content they create.

By using this software, users acknowledge that they have read, understood, and agreed to abide by the above guidelines and disclaimers. We strongly encourage users to approach this technology with caution, integrity, and respect for the well-being and rights of others.

Remember, technology should be used to empower and inspire, not to harm or deceive. Let's strive for ethical and responsible use of deep fake technology for the betterment of society.



  
