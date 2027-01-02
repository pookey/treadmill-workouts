# Body scan, on the web

The iPhone app's body tracking for someone who doesn't have the app: a page to add to the Home Screen. Ten photos, hands-free by voice, become sizes for the chest, waist, top and bottom of the hips, and each upper arm, forearm, thigh and calf. Tape figures go beside them, along with neck, shoulders and weight.

- **Measuring** happens on the phone. `site/js/body.js` has the same sums as `macos/Sources/PadKit/Body`, and both are tested against `test/fixtures.json`. After a change to the Swift, run `WRITE_WEB_FIXTURES=1 swift test --filter BodyWebFixture` and then the web tests.
- **Tape sets the level.** Where photos and tape were done within three days of each other, their ratio is averaged over every such time, and that one figure is applied to all check-ins. So a tape held wrong once counts for little, and the trend keeps its shape.
- **What counts as a change** starts from typical scatter and goes over to the person's own after four check-ins within three days.
- **See your body in 3D** shows one check-in as a figure to turn and zoom. It's a neutral figure with a head, hands and feet, shaped to the sizes and to the proportions, posture and curves in that check-in's front and side outlines. The face, hair, hands and feet are nobody's.
- **Compare** lays two check-ins over each other: as a 3D figure to turn and zoom, as outlines, and the photos side by side. Changes too small to be sure of are drawn as none.
- **Photos are kept**, all ten of each check-in with the joints that were found, so that they can be measured again when this gets better. Raise `METHOD` in `body.js` when sizes change: different methods are never compared.

- **Two slow turns on video** can follow the photos, arms out and then hands behind the head, to find out whether video reads better. It's a test: the sizes stand beside the photos' and count for nothing else. `site/js/turn.js` is a copy of `BodyTurn.swift`, tested against `test/turn.json` (`WRITE_WEB_FIXTURES=1 swift test --filter BodyTurnTests`). The phone looks at stills taken while it films, since a browser is too slow to look at everything live. The videos are kept and sent in pieces after everything else, so a check-in never waits for them or fails with them. A turn that was skipped or couldn’t be measured keeps the reason, and its check-in has a button to measure the kept video later.

The page's own instructions, tape included, are in `site/help.json` and open to anyone at `/#help`.

## Who can see what

Photos, videos and check-ins are encrypted in S3 and accounts in DynamoDB, with a KMS key of their own (`alias/body-scan`). Anyone in the AWS account who may use that key can read them; the page says so before someone signs up. Passwords are kept as scrypt hashes. Nothing is public, and accounts need an invite. The page may only talk to its own address. Deleted photos and videos go within 30 days; "Delete everything" is at once.

## Running it

```sh
web/fetch-vendor.sh && node web/server/dev.mjs     # on this computer, in memory
node --test web/test/*.test.js
AWS_PROFILE=… web/deploy.sh tracking.example.com    # set up or update
AWS_PROFILE=… web/invite.sh tracking.example.com    # a link for a new account
AWS_PROFILE=… web/invite.sh tracking.example.com sam  # a link to set a new password for sam
```

To get photos for re-processing: `aws s3 sync s3://<DataBucket>/<uid>/ <somewhere safe>`. `c_<id>` is a check-in (JSON), `p_<id>_front0` to `p_<id>_side4` its photos (JPEG). `v_<id>_out00`, `01` and so on are the pieces of a video (MP4 or WebM), `up` the one with hands behind the head: `cat v_<id>_out* > out.mp4`. Keep them out of this repository.

## The same in the iPhone app

Body tracking in the iPhone app and this page keep the same features, so a change to one is a change to both. The app runs `site/js/body3d.js`, `site/body3d.css` and `site/body3d.json` as they are.

## Made with

The 3D figure comes from [MakeHuman](https://github.com/makehumancommunity/makehuman)'s base mesh and shapes (CC0), posed and mixed by `make-figure.py`. `node web/check-figure.mjs .` measures it against published averages for adults and lists faults in the mesh.

[ONNX Runtime Web](https://github.com/microsoft/onnxruntime) (MIT), [MoveNet](https://huggingface.co/Xenova/movenet-singlepose-lightning) for joints and [MODNet](https://github.com/ZHKKKe/MODNet) for the outline (both Apache 2.0), downloaded by `fetch-vendor.sh` and served from the page's own address. The size factors were fitted on Amazon's BodyM set (CC BY-NC 4.0), so this isn't for commercial use.
