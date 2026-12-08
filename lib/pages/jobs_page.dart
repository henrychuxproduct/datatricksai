import 'package:flutter/material.dart';

import 'dashboard_user/opportunity_model.dart';
import 'dashboard_user/theme_constants.dart';
import 'dashboard_user/opp_grid.dart';

// ===========================================================================
// JOBS PAGE — main landing tab, gated by verification/exam/payment status
// ===========================================================================

class JobsPage extends StatefulWidget {
  final List<Opp> opps;
  final void Function(Opp) onSubmit;
  final String userEmail;
  final VoidCallback onGoToOnboarding;
  final bool isVerified;
  final bool examPassed;
  final bool paymentComplete;

  const JobsPage({
    super.key,
    required this.opps,
    required this.onSubmit,
    required this.userEmail,
    required this.onGoToOnboarding,
    required this.isVerified,
    required this.examPassed,
    required this.paymentComplete,
  });

  @override
  State<JobsPage> createState() => _JobsPageState();
}

class _JobsPageState extends State<JobsPage> {
  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(28),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Welcome back',
            style: const TextStyle(color: textPrimary, fontWeight: FontWeight.w700, fontSize: 17),
          ),
          const SizedBox(height: 4),
          Text(widget.userEmail, style: const TextStyle(color: textMuted, fontSize: 12)),
          const SizedBox(height: 18),

          if (!widget.isVerified) _StatusBanner(
            icon: Icons.hourglass_top_rounded,
            color: amber,
            bg: amberLight,
            text: 'Your account is still under review. Some opportunities may be limited until verification completes.',
          ),
          if (widget.isVerified && !widget.paymentComplete) _StatusBanner(
            icon: Icons.payment_rounded,
            color: amber,
            bg: amberLight,
            text: 'Update your payment information to unlock the onboarding exam and all opportunities.',
          ),
          if (widget.isVerified && widget.paymentComplete && !widget.examPassed) _StatusBanner(
            icon: Icons.school_rounded,
            color: primary,
            bg: primaryLight,
            text: 'Pass the onboarding exam to start submitting interest in opportunities.',
            actionLabel: 'Go to onboarding',
            onAction: widget.onGoToOnboarding,
          ),

          const SizedBox(height: 8),
          const Text(
            'Available opportunities',
            style: TextStyle(color: textPrimary, fontWeight: FontWeight.w700, fontSize: 15),
          ),
          const SizedBox(height: 14),

          OppGrid(
            opps: widget.opps,
            onSubmit: widget.onSubmit,
            examPassed: widget.examPassed,
            onGoToOnboarding: widget.onGoToOnboarding,
          ),
        ],
      ),
    );
  }
}

class _StatusBanner extends StatelessWidget {
  final IconData icon;
  final Color color;
  final Color bg;
  final String text;
  final String? actionLabel;
  final VoidCallback? onAction;

  const _StatusBanner({
    required this.icon,
    required this.color,
    required this.bg,
    required this.text,
    this.actionLabel,
    this.onAction,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: color.withValues(alpha: 0.35)),
        ),
        child: Row(
          children: [
            Icon(icon, color: color, size: 18),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                text,
                style: TextStyle(color: color, fontSize: 12, fontWeight: FontWeight.w600, height: 1.4),
              ),
            ),
            if (actionLabel != null && onAction != null) ...[
              const SizedBox(width: 12),
              TextButton(
                onPressed: onAction,
                style: TextButton.styleFrom(foregroundColor: color),
                child: Text(actionLabel!, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12)),
              ),
            ],
          ],
        ),
      ),
    );
  }
}