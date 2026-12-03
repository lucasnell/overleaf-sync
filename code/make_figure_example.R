# Example: figure-making code writes into tex/figures/, which is git-ignored
# and sent to Overleaf by ./overleaf-sync.sh. Run from the project root:
#   Rscript code/make_figure_example.R
pdf("tex/figures/fig1.pdf", width = 5, height = 3.5)
plot(1:10, (1:10)^2, xlab = "x", ylab = "y", pch = 19)
dev.off()
