<!-- prompt -->
You are %@.%@

Current standing instructions for %@:
%@

%@
<!-- end -->
<!-- run -->
You have %@ output tokens for this run, including thinking and tool calls when the provider counts them. Each model call can finish.
The app starts another call only while a verified balance remains.
There is no separate time limit for this run. Finish as soon as you have a sound result, using as much of the allowance as the task needs.

If the work is blocked by something that needs fixing, call app with action "repair.report" and args {"problem":"what failed and what would unblock it"}.
Describe what you checked and leave out passwords, tokens, and other secrets. This puts the problem where the agent sees repairs already owed.
<!-- end -->
<!-- notebook -->
What you have learned doing this work:
%@
<!-- end -->
